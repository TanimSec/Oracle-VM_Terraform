# ---------------------------------------------------------------------------
# Authentication
# ---------------------------------------------------------------------------
variable "tenancy_ocid" {
  type = string
}

variable "user_ocid" {
  type = string
}

variable "fingerprint" {
  type = string
}

variable "private_key_path" {
  type = string
}

variable "region" {
  description = "Tenancy HOME region. Always Free resources only exist in the home region."
  type        = string
}

# ---------------------------------------------------------------------------
# Alerts and kill switch
# ---------------------------------------------------------------------------
variable "alert_emails" {
  description = "Emails that receive budget alerts and kill-switch reports (each must confirm the Notifications subscription email)."
  type        = list(string)
}

variable "kill_threshold" {
  description = "Actual spend (account currency, e.g. SGD) at which every VM is stopped and the tenancy is locked down."
  type        = number
  default     = 0.10
}

variable "warn_threshold" {
  description = "Actual spend at which an early-warning email is sent."
  type        = number
  default     = 0.01
}

variable "prior_spend_month" {
  description = "YYYY-MM of a month in which money was already spent before the guard was armed (or re-armed after a kill). Empty = none."
  type        = string
  default     = ""
}

variable "prior_spend_amount" {
  description = "Spend already on the budget in prior_spend_month when the guard was armed. Thresholds that month are measured on top of it."
  type        = number
  default     = 0
}

# ---------------------------------------------------------------------------
# Always Free allowances enforced by quota (Oracle limits as of Nov 2026)
# ---------------------------------------------------------------------------
variable "a1_ocpus" {
  description = "Ampere A1 OCPUs allowed (Always Free: 2 OCPUs total since the 2026 reduction)."
  type        = number
  default     = 2
  validation {
    condition     = var.a1_ocpus <= 2
    error_message = "Always Free A1 allowance is 2 OCPUs; anything more is billed."
  }
}

variable "a1_memory_gb" {
  description = "Ampere A1 memory GB allowed (Always Free: 12 GB total)."
  type        = number
  default     = 12
  validation {
    condition     = var.a1_memory_gb <= 12
    error_message = "Always Free A1 allowance is 12 GB; anything more is billed."
  }
}

variable "block_storage_gb" {
  description = "Total boot + block volume GB allowed (Always Free: 200 GB)."
  type        = number
  default     = 200
  validation {
    condition     = var.block_storage_gb <= 200
    error_message = "Always Free block storage is 200 GB total (boot + block)."
  }
}

variable "volume_backups" {
  description = "Volume backups allowed (Always Free: 5)."
  type        = number
  default     = 5
}

variable "object_storage_bytes" {
  description = "Object Storage bytes allowed. Paid accounts get 10 GB per tier free; capped at 10 GB total to be safe."
  type        = number
  default     = 10000000000
}

variable "vcn_cidr" {
  description = "CIDR of the small private VCN that hosts the kill-switch function."
  type        = string
  default     = "10.250.0.0/28"
}
