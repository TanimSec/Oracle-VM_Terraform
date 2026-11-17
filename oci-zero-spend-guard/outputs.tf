output "budget_id" {
  value = oci_budget_budget.guard.id
}

output "function_id" {
  value = oci_functions_function.kill_switch.id
}

output "quota_policies" {
  value = concat([oci_limits_quota.core.name], [for q in oci_limits_quota.paid : q.name])
}

output "zeroed_paid_families" {
  value = local.paid_families
}
