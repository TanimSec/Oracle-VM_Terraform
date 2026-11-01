data "oci_identity_availability_domains" "ads" {
  compartment_id = var.compartment_ocid
}

resource "oci_core_vcn" "coolify" {
  compartment_id = var.compartment_ocid
  display_name   = "coolify-vcn"
  cidr_blocks    = [var.vcn_cidr]
  dns_label      = "coolifyvcn"
}

resource "oci_core_internet_gateway" "coolify" {
  compartment_id = var.compartment_ocid
  vcn_id         = oci_core_vcn.coolify.id
  display_name   = "coolify-internet-gateway"
  enabled        = true
}

resource "oci_core_route_table" "coolify" {
  compartment_id = var.compartment_ocid
  vcn_id         = oci_core_vcn.coolify.id
  display_name   = "coolify-public-route-table"

  route_rules {
    destination       = "0.0.0.0/0"
    destination_type  = "CIDR_BLOCK"
    network_entity_id = oci_core_internet_gateway.coolify.id
  }
}

resource "oci_core_security_list" "coolify" {
  compartment_id = var.compartment_ocid
  vcn_id         = oci_core_vcn.coolify.id
  display_name   = "coolify-security-list"

  dynamic "ingress_security_rules" {
    for_each = var.allowed_admin_ips
    content {
      protocol    = "6"
      source      = ingress_security_rules.value
      description = "SSH restricted to admin IP range"
      tcp_options {
        min = 22
        max = 22
      }
    }
  }

  ingress_security_rules {
    protocol    = "6"
    source      = "0.0.0.0/0"
    description = "HTTP for application traffic and certificate validation"
    tcp_options {
      min = 80
      max = 80
    }
  }

  ingress_security_rules {
    protocol    = "6"
    source      = "0.0.0.0/0"
    description = "HTTPS for hosted applications"
    tcp_options {
      min = 443
      max = 443
    }
  }

  dynamic "ingress_security_rules" {
    for_each = var.allowed_admin_ips
    content {
      protocol    = "6"
      source      = ingress_security_rules.value
      description = "Coolify dashboard restricted to admin IP range"
      tcp_options {
        min = 8000
        max = 8000
      }
    }
  }

  egress_security_rules {
    protocol    = "all"
    destination = "0.0.0.0/0"
    description = "Outbound traffic"
  }
}

resource "oci_core_subnet" "coolify" {
  compartment_id             = var.compartment_ocid
  vcn_id                     = oci_core_vcn.coolify.id
  display_name               = "coolify-public-subnet"
  cidr_block                 = var.subnet_cidr
  route_table_id             = oci_core_route_table.coolify.id
  security_list_ids          = [oci_core_security_list.coolify.id]
  prohibit_public_ip_on_vnic = false
  prohibit_internet_ingress  = false
  dns_label                  = "coolifypub"
}

resource "oci_core_instance" "coolify" {
  compartment_id      = var.compartment_ocid
  availability_domain = data.oci_identity_availability_domains.ads.availability_domains[0].name
  display_name        = var.instance_name
  shape               = "VM.Standard.A1.Flex"

  shape_config {
    ocpus         = var.ocpus
    memory_in_gbs = var.memory_gbs
  }

  create_vnic_details {
    subnet_id        = oci_core_subnet.coolify.id
    assign_public_ip = true
    display_name     = "coolify-primary-vnic"
    hostname_label   = "coolify"
  }

  source_details {
    source_type             = "image"
    source_id               = var.image_ocid
    boot_volume_size_in_gbs = var.boot_volume_gbs
  }

  metadata = {
    ssh_authorized_keys = var.ssh_public_key
    user_data           = filebase64("${path.module}/cloud-init.yaml")
  }

  preserve_boot_volume = false

  lifecycle {
    precondition {
      condition     = var.ocpus >= 1 && var.ocpus <= 4 && var.memory_gbs >= 6 && var.memory_gbs <= 24
      error_message = "This configuration must stay within the Always Free A1 allowance: 1-4 OCPUs and 6-24 GB RAM."
    }
    precondition {
      condition     = var.boot_volume_gbs >= 50
      error_message = "Use at least a 50 GB boot volume."
    }
    precondition {
      condition     = var.boot_volume_gbs + var.data_volume_gbs <= 200
      error_message = "Boot plus data volume must not exceed the 200 GB combined Always Free storage allowance."
    }
    precondition {
      condition     = var.data_volume_gbs >= 50
      error_message = "OCI block volumes have a 50 GB minimum size."
    }
  }
}

resource "oci_core_volume" "coolify_data" {
  compartment_id      = var.compartment_ocid
  availability_domain = data.oci_identity_availability_domains.ads.availability_domains[0].name
  display_name        = "coolify-data-150gb"
  size_in_gbs         = var.data_volume_gbs
}

resource "oci_core_volume_attachment" "coolify_data" {
  attachment_type = "paravirtualized"
  instance_id     = oci_core_instance.coolify.id
  volume_id       = oci_core_volume.coolify_data.id
  display_name    = "coolify-data-volume-attachment"
}
