# ---------------------------------------------------------------------------
# Layer 1 - PREVENTION: compartment quotas (hard caps OCI enforces at create time)
#
# Quotas stop a paid resource from ever being created, which is the only way
# to get "zero spend" on a Pay-As-You-Go account (budgets only react after
# money has been spent). Existing resources are never touched by a quota.
# ---------------------------------------------------------------------------

locals {
  # Families that have an Always Free allowance. Each family is zeroed, then
  # the free amount is allowed back. Order matters: within one quota policy a
  # later statement overrides an earlier one for the same quota.
  #
  # The kill switch locks the tenancy down by deleting every "set" line from
  # this policy, leaving all of these families at zero.
  core_quota_statements = [
    # Compute: only Ampere A1 up to the Always Free allowance. No E2 Micro
    # (its 50 GB boot volume would push storage over 200 GB), no paid shapes,
    # no GPUs, no dedicated hosts, no custom images (they cost storage).
    "zero compute quotas in tenancy",
    "zero compute-core quotas in tenancy",
    "set compute-core quota standard-a1-core-count to ${var.a1_ocpus} in tenancy",
    "zero compute-memory quotas in tenancy",
    "set compute-memory quota standard-a1-memory-count to ${var.a1_memory_gb} in tenancy",

    # Block storage: 200 GB boot + block combined, 5 backups, no cross-region replicas.
    "zero block-storage quotas in tenancy",
    "set block-storage quota total-storage-gb to ${var.block_storage_gb} in tenancy",
    "set block-storage quota backup-count to ${var.volume_backups} in tenancy",
    "set block-storage quota volume-count to 10 in tenancy",

    # Object storage.
    "zero object-storage quotas in tenancy",
    "set object-storage quota storage-bytes to ${format("%.0f", var.object_storage_bytes)} in tenancy",

    # Load balancing: 1 flexible LB at 10 Mbps, 1 network load balancer.
    "zero load-balancer quotas in tenancy",
    "set load-balancer quota lb-flexible-count to 1 in tenancy",
    "set load-balancer quota lb-flexible-bandwidth-sum to 10 in tenancy",
    "zero network-load-balancer-api quotas in tenancy",
    "set network-load-balancer-api quota max-nlb-flexible-count to 1 in tenancy",

    # Database: only the 2 Always Free Autonomous Databases.
    "zero database quotas in tenancy",
    "set database quota adb-free-count to 2 in tenancy",

    # Connector Hub: 2 free connectors. APM: free-tier domain only.
    "zero service-connector-hub quotas in tenancy",
    "set service-connector-hub quota service-connector-count to 2 in tenancy",
    "zero apm quotas in tenancy",
    "set apm quota apm-free-domain-count to 1 in tenancy",

    # Always Free only exists in the home region: never subscribe to another
    # (zero blocks new subscriptions; the existing home region is unaffected).
    "zero regions quotas in tenancy",

    # Vault: block the paid vault types; the default virtual vault stays free.
    "zero kms quota virtual-private-vault-count in tenancy",
    "zero kms quota virtual-private-vault-keyversion-count in tenancy",
    "zero kms quota virtual-private-vault-softwarekeyversion-count in tenancy",
    "zero kms quota hsm-cluster-count in tenancy",
    "zero kms quota external-vault-count in tenancy",
    "zero kms quota external-vault-keyversion-count in tenancy",
    "zero kms quota external-privateendpoint-count in tenancy",
  ]

  # Families left untouched: free control-plane services, things this guard
  # needs (functions, events, notifications, logging, networking), and DNS
  # (VCN creation relies on it).
  untouched_families = [
    "cloud-shell", "cloudguard", "compartments", "dashboard", "dns", "events",
    "faas", "identity", "limits", "logging", "management-agent",
    "network-path-analyzer", "notifications", "oci-bastion", "osmh",
    "resource-manager", "resource-scheduler", "subscription-pricing", "vcn",
    "vulnerability-scanning", "email-delivery",
  ]

  # Families handled in the core policy above.
  core_families = [
    "compute", "block-storage", "object-storage", "load-balancer",
    "network-load-balancer-api", "database", "service-connector-hub", "apm",
    "regions", "kms",
  ]

  # Every remaining quota-capable family is a paid service with no free
  # allowance (or one this tenancy does not use): zero it.
  paid_families = sort(setsubtract(
    toset(keys(local.quota_families)),
    toset(concat(local.untouched_families, local.core_families))
  ))

  quota_families = {
    for svc, defs in data.oci_limits_limit_definitions.all :
    svc => [for d in defs.limit_definitions : d.name if d.are_quotas_supported]
    if length([for d in defs.limit_definitions : d if d.are_quotas_supported]) > 0
  }

  paid_statements = [for f in local.paid_families : "zero ${f} quotas in tenancy"]
}

data "oci_limits_services" "all" {
  compartment_id = var.tenancy_ocid
}

data "oci_limits_limit_definitions" "all" {
  for_each       = toset([for s in data.oci_limits_services.all.services : s.name])
  compartment_id = var.tenancy_ocid
  service_name   = each.key
}

resource "oci_limits_quota" "core" {
  compartment_id = var.tenancy_ocid
  name           = "zero-spend-core"
  description    = "Always Free allowances only (managed by oci-zero-spend-guard)."
  statements     = local.core_quota_statements

  # The kill switch rewrites these statements during a lockdown. Terraform
  # restores them on the next apply, which is how you deliberately unlock.
}

# Quota policies are capped in statement count, so paid families are split
# across chunks of 40.
resource "oci_limits_quota" "paid" {
  count          = ceil(length(local.paid_statements) / 40)
  compartment_id = var.tenancy_ocid
  name           = "zero-spend-paid-services-${count.index + 1}"
  description    = "Zero quota for paid services with no Always Free allowance (managed by oci-zero-spend-guard)."
  statements     = slice(local.paid_statements, count.index * 40, min(length(local.paid_statements), (count.index + 1) * 40))
}
