variable "tenancy_ocid" {
  description = "The OCID of the tenancy / root compartment"
  type        = string
}

variable "user_ocid" {
  description = "User OCID with permissions to create budgets, IAM policies, and functions"
  type        = string
  default     = ""
}

variable "fingerprint" {
  description = "Fingerprint for OCI API key"
  type        = string
  default     = ""
}

variable "private_key_path" {
  description = "Path to OCI private key PEM file"
  type        = string
  default     = ""
}

variable "region" {
  description = "OCI region identifier (e.g. ap-mumbai-1, ap-hyderabad-1)"
  type        = string
  default     = "ap-mumbai-1"
}

variable "budget_amount" {
  description = "Monthly budget limit in account currency (e.g. 1 SGD or 1 USD)"
  type        = number
  default     = 1
}

variable "alert_email" {
  description = "Recipient email address for budget warning alerts"
  type        = string
}

variable "subnet_id" {
  description = "OCID of an existing public or private subnet where the stop-function will attach"
  type        = string
  default     = ""
}

