# ---------------------------------------------------------------------------
# Layer 3 - RESPONSE: budget alert -> Events -> kill-switch Function
# All components below are free: Functions (2M invocations/month free),
# Events, Notifications (1,000 emails/month free), Logging (10 GB/month free),
# VCN and Service Gateway (no charge).
# ---------------------------------------------------------------------------

data "oci_objectstorage_namespace" "ns" {
  compartment_id = var.tenancy_ocid
}

data "oci_core_services" "all" {
  filter {
    name   = "name"
    values = ["All .* Services In Oracle Services Network"]
    regex  = true
  }
}

# --- Private network: the function reaches OCI APIs through a Service Gateway
resource "oci_core_vcn" "guard" {
  compartment_id = var.tenancy_ocid
  display_name   = "zero-spend-guard-vcn"
  cidr_blocks    = [var.vcn_cidr]
}

resource "oci_core_service_gateway" "guard" {
  compartment_id = var.tenancy_ocid
  vcn_id         = oci_core_vcn.guard.id
  display_name   = "zero-spend-guard-sgw"
  services {
    service_id = data.oci_core_services.all.services[0].id
  }
}

resource "oci_core_route_table" "guard" {
  compartment_id = var.tenancy_ocid
  vcn_id         = oci_core_vcn.guard.id
  display_name   = "zero-spend-guard-rt"
  route_rules {
    destination       = data.oci_core_services.all.services[0].cidr_block
    destination_type  = "SERVICE_CIDR_BLOCK"
    network_entity_id = oci_core_service_gateway.guard.id
  }
}

resource "oci_core_security_list" "guard" {
  compartment_id = var.tenancy_ocid
  vcn_id         = oci_core_vcn.guard.id
  display_name   = "zero-spend-guard-sl"
  egress_security_rules {
    destination      = data.oci_core_services.all.services[0].cidr_block
    destination_type = "SERVICE_CIDR_BLOCK"
    protocol         = "6"
    tcp_options {
      min = 443
      max = 443
    }
  }
}

resource "oci_core_subnet" "guard" {
  compartment_id             = var.tenancy_ocid
  vcn_id                     = oci_core_vcn.guard.id
  display_name               = "zero-spend-guard-private"
  cidr_block                 = var.vcn_cidr
  prohibit_public_ip_on_vnic = true
  route_table_id             = oci_core_route_table.guard.id
  security_list_ids          = [oci_core_security_list.guard.id]
}

# --- Code archive (build/package.py -> build/function.zip -> private bucket)
# Code-only functions: no container image, registry or Docker needed. The zip
# (~tens of MB) is far inside the free Object Storage allowance.
locals {
  archive_path = "${path.module}/build/function.zip"
  archive_md5  = filemd5(local.archive_path)
}

resource "oci_objectstorage_bucket" "artifacts" {
  compartment_id = var.tenancy_ocid
  namespace      = data.oci_objectstorage_namespace.ns.namespace
  name           = "zero-spend-guard-artifacts"
  access_type    = "NoPublicAccess"
  storage_tier   = "Standard"
}

resource "oci_objectstorage_object" "archive" {
  namespace = data.oci_objectstorage_namespace.ns.namespace
  bucket    = oci_objectstorage_bucket.artifacts.name
  object    = "kill-switch-${local.archive_md5}.zip"
  source    = local.archive_path
}

# --- Notifications: kill-switch reports (confirm the subscription email!)
resource "oci_ons_notification_topic" "guard" {
  compartment_id = var.tenancy_ocid
  name           = "zero-spend-guard"
  description    = "Kill-switch reports from oci-zero-spend-guard"
}

resource "oci_ons_subscription" "email" {
  for_each       = toset(var.alert_emails)
  compartment_id = var.tenancy_ocid
  topic_id       = oci_ons_notification_topic.guard.id
  protocol       = "EMAIL"
  endpoint       = each.value
}

# --- Function
resource "oci_functions_application" "guard" {
  compartment_id = var.tenancy_ocid
  display_name   = "zero-spend-guard"
  subnet_ids     = [oci_core_subnet.guard.id]
  shape          = "GENERIC_X86"
}

resource "oci_functions_function" "kill_switch" {
  application_id     = oci_functions_application.guard.id
  display_name       = "kill-switch"
  memory_in_mbs      = "256"
  timeout_in_seconds = 300

  source_details {
    source_type = "ARCHIVE"
    handler     = "func.handler"
    archive_source_details {
      archive_source_type = "OBJECT_STORAGE_ARCHIVE"
      namespace           = data.oci_objectstorage_namespace.ns.namespace
      bucket              = oci_objectstorage_bucket.artifacts.name
      object              = oci_objectstorage_object.archive.object
    }
    runtime_config {
      runtime_config_type    = "FUNCTION_UPDATE"
      functions_runtime_name = "python312.ol9"
    }
  }

  config = {
    BUDGET_ID       = oci_budget_budget.guard.id
    KILL_THRESHOLD  = tostring(var.kill_threshold)
    TOPIC_ID        = oci_ons_notification_topic.guard.id
    CORE_QUOTA_NAME    = oci_limits_quota.core.name
    PRIOR_SPEND_MONTH  = var.prior_spend_month
    PRIOR_SPEND_AMOUNT = tostring(var.prior_spend_amount)
  }

  depends_on = [oci_identity_policy.faas_service]
}

resource "oci_logging_log_group" "guard" {
  compartment_id = var.tenancy_ocid
  display_name   = "zero-spend-guard"
}

resource "oci_logging_log" "invoke" {
  log_group_id       = oci_logging_log_group.guard.id
  display_name       = "kill-switch-invoke"
  log_type           = "SERVICE"
  is_enabled         = true
  retention_duration = 30
  configuration {
    source {
      category    = "invoke"
      resource    = oci_functions_application.guard.id
      service     = "functions"
      source_type = "OCISERVICE"
    }
  }
}

# --- Identity: the function (and only it) may stop compute and edit quotas
resource "oci_identity_dynamic_group" "kill_switch" {
  compartment_id = var.tenancy_ocid
  name           = "zero-spend-guard-fn"
  description    = "The zero-spend-guard kill-switch function"
  matching_rule  = "ALL {resource.type = 'fnfunc', resource.id = '${oci_functions_function.kill_switch.id}'}"
}

resource "oci_identity_policy" "kill_switch" {
  compartment_id = var.tenancy_ocid
  name           = "zero-spend-guard-fn"
  description    = "Permissions for the zero-spend-guard kill switch"
  statements = [
    "Allow dynamic-group ${oci_identity_dynamic_group.kill_switch.name} to read usage-budgets in tenancy",
    "Allow dynamic-group ${oci_identity_dynamic_group.kill_switch.name} to inspect compartments in tenancy",
    "Allow dynamic-group ${oci_identity_dynamic_group.kill_switch.name} to inspect tenancies in tenancy",
    "Allow dynamic-group ${oci_identity_dynamic_group.kill_switch.name} to use instance-family in tenancy",
    "Allow dynamic-group ${oci_identity_dynamic_group.kill_switch.name} to use compute-management-family in tenancy",
    "Allow dynamic-group ${oci_identity_dynamic_group.kill_switch.name} to use autonomous-database-family in tenancy",
    "Allow dynamic-group ${oci_identity_dynamic_group.kill_switch.name} to manage quota in tenancy",
    "Allow dynamic-group ${oci_identity_dynamic_group.kill_switch.name} to use ons-topics in tenancy",
  ]
}

resource "oci_identity_policy" "faas_service" {
  compartment_id = var.tenancy_ocid
  name           = "zero-spend-guard-faas-service"
  description    = "Let the kill-switch application read its code archive and use its subnet"
  statements = [
    "Allow any-user to read objects in tenancy where all {request.principal.type = 'fnapp', request.principal.id = '${oci_functions_application.guard.id}', target.bucket.name = '${oci_objectstorage_bucket.artifacts.name}'}",
    "Allow service faas to use virtual-network-family in tenancy",
  ]
}

# --- Tripwire: every budget alert invokes the function; the function itself
# re-reads the guard budget and only acts at or above the kill threshold.
resource "oci_events_rule" "tripwire" {
  compartment_id = var.tenancy_ocid
  display_name   = "zero-spend-guard-tripwire"
  description    = "Budget alert -> kill-switch function"
  is_enabled     = true
  condition      = jsonencode({ eventType = ["com.oraclecloud.budgets.createtriggeredalert"] })
  actions {
    actions {
      action_type = "FAAS"
      is_enabled  = true
      function_id = oci_functions_function.kill_switch.id
    }
  }
}
