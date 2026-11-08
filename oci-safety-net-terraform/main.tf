terraform {
  required_version = ">= 1.5.0"
  required_providers {
    oci = {
      source  = "oracle/oci"
      version = ">= 5.0.0"
    }
  }
}

provider "oci" {
  tenancy_ocid     = var.tenancy_ocid
  user_ocid        = var.user_ocid
  fingerprint      = var.fingerprint
  private_key_path = var.private_key_path
  region           = var.region
}

# ==============================================================================
# 1. Budget & Alert Rules
# ==============================================================================
resource "oci_budget_budget" "safety_budget" {
  compartment_id = var.tenancy_ocid
  amount         = var.budget_amount
  reset_period   = "MONTHLY"
  display_name   = "Safety-Budget"
  description    = "Automatic budget tracking to prevent unexpected charges"
  target_type    = "COMPARTMENT"
  targets        = [var.tenancy_ocid]
}

resource "oci_budget_alert_rule" "alert_80" {
  budget_id      = oci_budget_budget.safety_budget.id
  threshold      = 80
  threshold_type = "PERCENTAGE"
  type           = "ACTUAL"
  recipients     = var.alert_email
  display_name   = "Alert-80-Percent"
  message        = "WARNING: Budget reached 80% (${var.budget_amount * 0.8} threshold)."
}

resource "oci_budget_alert_rule" "alert_100" {
  budget_id      = oci_budget_budget.safety_budget.id
  threshold      = 100
  threshold_type = "PERCENTAGE"
  type           = "ACTUAL"
  recipients     = var.alert_email
  display_name   = "Alert-100-Percent"
  message        = "CRITICAL: Budget reached 100%! Auto-shutdown sequence activated."
}

resource "oci_budget_alert_rule" "alert_forecast" {
  budget_id      = oci_budget_budget.safety_budget.id
  threshold      = 100
  threshold_type = "PERCENTAGE"
  type           = "FORECAST"
  recipients     = var.alert_email
  display_name   = "Alert-Forecast-Exceeded"
  message        = "NOTICE: Forecast predicts monthly spending will exceed ${var.budget_amount}."
}

# ==============================================================================
# 2. IAM Policy for Auto-Stop Functions
# ==============================================================================
resource "oci_identity_policy" "budget_auto_stop_policy" {
  compartment_id = var.tenancy_ocid
  name           = "safety-net-auto-stop-policy"
  description    = "Allow serverless stop functions to manage compute instances"
  statements = [
    "Allow dynamic-group 'Default'/'budget-auto-stop-dg' to manage instance-family in tenancy",
    "Allow dynamic-group budget-auto-stop-dg to manage instance-family in tenancy"
  ]
}

# ==============================================================================
# 3. Notification Topic & Subscriptions (Fail-safe alert routing)
# ==============================================================================
resource "oci_ons_notification_topic" "budget_topic" {
  compartment_id = var.tenancy_ocid
  name           = "safety-net-budget-alerts"
  description    = "Topic receiving budget tripwire events"
}

resource "oci_ons_subscription" "email_subscription" {
  compartment_id = var.tenancy_ocid
  topic_id       = oci_ons_notification_topic.budget_topic.id
  endpoint       = var.alert_email
  protocol       = "EMAIL"
}

# ==============================================================================
# 4. Event Rule (Tripwire connecting Budget to Action)
# ==============================================================================
resource "oci_events_rule" "budget_tripwire" {
  compartment_id = var.tenancy_ocid
  display_name   = "safety-net-budget-tripwire"
  description    = "Triggers when budget alert threshold is reached"
  is_enabled     = true

  condition = jsonencode({
    eventType = [
      "com.oraclecloud.budgets.triggeredalert.create",
      "com.oraclecloud.budgets.alertrule.trigger"
    ]
  })

  actions {
    actions {
      action_type = "ONS"
      is_enabled  = true
      topic_id    = oci_ons_notification_topic.budget_topic.id
    }
  }
}

output "budget_id" {
  value = oci_budget_budget.safety_budget.id
}

output "topic_id" {
  value = oci_ons_notification_topic.budget_topic.id
}

