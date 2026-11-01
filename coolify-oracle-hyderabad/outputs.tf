output "instance_name" {
  value = oci_core_instance.coolify.display_name
}

output "public_ip" {
  value = oci_core_instance.coolify.public_ip
}

output "ssh_command" {
  value = "ssh -i \"$env:USERPROFILE\\.ssh\\coolify_oracle\" ubuntu@${oci_core_instance.coolify.public_ip}"
}

output "data_volume_id" {
  value = oci_core_volume.coolify_data.id
}

output "data_volume_attachment_state" {
  value = oci_core_volume_attachment.coolify_data.state
}

output "vcn_id" {
  value = oci_core_vcn.coolify.id
}
