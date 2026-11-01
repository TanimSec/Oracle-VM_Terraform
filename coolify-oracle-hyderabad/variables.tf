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
  description = "Local path to the OCI API signing private key PEM"
  type        = string
}

variable "region" {
  type    = string
  default = "ap-hyderabad-1"
}

variable "compartment_ocid" {
  description = "Root tenancy compartment OCID, or another target compartment OCID"
  type        = string
}

variable "image_ocid" {
  description = "Ubuntu 24.04 Minimal ARM64 image OCID in ap-hyderabad-1"
  type        = string
}

variable "ssh_public_key" {
  description = "Contents of the SSH public key file, never the private key"
  type        = string
}

variable "allowed_admin_ips" {
  description = "Public IPv4 CIDRs allowed to access SSH and Coolify admin UI"
  type        = list(string)
  default     = ["203.0.113.10/32"]
}

variable "instance_name" {
  type    = string
  default = "coolify-server"
}

variable "vcn_cidr" {
  type    = string
  default = "10.20.0.0/16"
}

variable "subnet_cidr" {
  type    = string
  default = "10.20.0.0/24"
}

variable "ocpus" {
  type    = number
  default = 2
}

variable "memory_gbs" {
  type    = number
  default = 12
}

variable "boot_volume_gbs" {
  type    = number
  default = 50
}

variable "data_volume_gbs" {
  type    = number
  default = 150
}
