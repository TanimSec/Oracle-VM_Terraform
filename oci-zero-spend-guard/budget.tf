# ---------------------------------------------------------------------------
# Layer 2 - DETECTION: monthly budget with absolute thresholds.
#
# Any spend at all means something outside the free tier exists:
#   >= warn_threshold  -> email
#   >= kill_threshold  -> email + kill switch
#   forecast >= kill   -> email
#
# If money was already spent this month before the guard was armed (or
# re-armed after a kill), set prior_spend_month/prior_spend_amount: extra
# "carry-over" rules then fire at prior + warn and prior + kill for that month,
# and the function measures spend on top of the prior amount. In every other
# month the carry-over rules are inert and the plain thresholds apply.
# ---------------------------------------------------------------------------

locals {
  recipients = join(", ", var.alert_emails)
  thresholds = merge(
    {
      warn = { amount = var.warn_threshold, msg = "WARNING: your OCI tenancy has started spending money this month (>= ${var.warn_threshold}). Kill switch fires at ${var.kill_threshold}. Check Billing > Cost Analysis now." }
      kill = { amount = var.kill_threshold, msg = "KILL SWITCH: spend reached ${var.kill_threshold} this month. All VMs are being stopped and quotas locked down." }
    },
    var.prior_spend_amount > 0 ? {
      warn-carryover = { amount = var.prior_spend_amount + var.warn_threshold, msg = "WARNING: new OCI spend on top of ${var.prior_spend_amount} already spent in ${var.prior_spend_month}. Check Billing > Cost Analysis now." }
      kill-carryover = { amount = var.prior_spend_amount + var.kill_threshold, msg = "KILL SWITCH: ${var.kill_threshold} of new spend on top of ${var.prior_spend_amount} in ${var.prior_spend_month}. All VMs are being stopped and quotas locked down." }
    } : {}
  )
}

resource "oci_budget_budget" "guard" {
  compartment_id = var.tenancy_ocid
  display_name   = "zero-spend-guard"
  description    = "Always Free guard. Kill switch at ${var.kill_threshold} of spend per month."
  amount         = 1
  reset_period   = "MONTHLY"
  target_type    = "COMPARTMENT"
  targets        = [var.tenancy_ocid]
}

resource "oci_budget_alert_rule" "actual" {
  for_each       = local.thresholds
  budget_id      = oci_budget_budget.guard.id
  display_name   = "zero-spend-${each.key}"
  type           = "ACTUAL"
  threshold_type = "ABSOLUTE"
  threshold      = each.value.amount
  recipients     = local.recipients
  message        = each.value.msg
}

resource "oci_budget_alert_rule" "forecast" {
  budget_id      = oci_budget_budget.guard.id
  display_name   = "zero-spend-forecast"
  type           = "FORECAST"
  threshold_type = "ABSOLUTE"
  threshold      = var.kill_threshold + var.prior_spend_amount
  recipients     = local.recipients
  message        = "NOTICE: OCI forecasts spend above ${var.kill_threshold + var.prior_spend_amount} this month. Something billable may be running."
}
