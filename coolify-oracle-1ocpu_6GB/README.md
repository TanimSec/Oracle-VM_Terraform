# Oracle Cloud Always Free Coolify server — Hyderabad

This is a **separate Terraform project/state** for the second Oracle tenancy. Do not copy the old account's `terraform.tfstate`, `terraform.tfstate.backup`, or `.terraform` directory into this folder.

## Intended resources

- Region: `ap-hyderabad-1` (must be the tenancy home region)
- Shape: `VM.Standard.A1.Flex`
- Compute: 2 OCPUs, 12 GB RAM
- OS: Ubuntu 24.04 Minimal ARM64 (image OCID must be copied from Hyderabad)
- Boot volume: 50 GB
- Separate data volume: 150 GB
- Combined boot + block storage: 200 GB
- Data volume attached as a paravirtualized volume; it is **not automatically formatted or mounted** by Terraform.

Oracle's current Always Free documentation describes 200 GB total combined boot and block volume storage in the home region. The 50 GB boot + 150 GB data split uses that full allowance. Confirm the new tenancy's Limits, Quotas and Usage page shows sufficient remaining Always Free block-volume capacity before applying. Do not create additional volumes or backups beyond the free limits.

Official reference: https://docs.oracle.com/en-us/iaas/Content/FreeTier/freetier_topic-Always_Free_Resources.htm

## 1. Configure the local OCI API key

The OCI API private key is separate from the SSH private key. The Terraform provider reads the API private key locally using `private_key_path`.

Expected path example:
`C:/Users/YOUR_WINDOWS_USERNAME/.oci/oci_api_key.pem`

Never upload or share the private key. The SSH key remains at:
`C:/Users/YOUR_WINDOWS_USERNAME/.ssh/coolify_oracle`

## 2. Create the real tfvars file

Copy `terraform.tfvars.example` to `terraform.tfvars`, then:
- Replace `YOUR_WINDOWS_USERNAME` with your Windows profile folder name.
- Replace `image_ocid` with the Canonical Ubuntu 24.04 Minimal **aarch64/ARM64** image OCID from `ap-hyderabad-1`.
- Confirm the tenancy/user OCIDs and fingerprint are for the second account.
- Confirm `203.0.113.10/32` is still the intended trusted admin network. It permits the entire /24 range, not only two individual addresses.

Keep `terraform.tfvars` private. It contains account identifiers and configuration.

## 3. Verify the account's free limits

In OCI Console, open Governance & Administration → Tenancy Management → Limits, Quotas and Usage. Check the home region and available Always Free Block Volume capacity. The configuration consumes 200 GB combined (50 GB boot + 150 GB data).

## 4. Initialize and preview

Run PowerShell in this folder:

```powershell
terraform init
terraform fmt -recursive
terraform validate
terraform plan
```

Review the plan. It should show one A1 instance, one VCN/network, one 150 GB block volume and one attachment. Do not apply if OCI indicates any resource is not Always Free eligible or the account lacks remaining free capacity.

Then, only after reviewing:

```powershell
terraform apply
```

A1 capacity is not guaranteed; an out-of-capacity error is a regional capacity issue, not a Terraform syntax issue.

## 5. After provisioning

Get the IP:

```powershell
terraform output -raw public_ip
```

SSH:

```powershell
ssh -i "$env:USERPROFILE\.ssh\coolify_oracle" ubuntu@PUBLIC_IP
```

The attached data volume must be identified, formatted, mounted persistently at `/data`, and tested before moving Docker's data root to `/data/docker` and installing Coolify. **Do not install Coolify or move Docker data until the data volume is mounted correctly.** The device name can vary; identify it with `lsblk` and confirm the 150 GB disk before formatting.

Coolify's dashboard port 8000 is restricted to `allowed_admin_ips`; ports 80/443 are public for hosted applications and HTTPS. Do not expose the dashboard to the whole internet.

## 6. State safety

This folder must have its own local `terraform.tfstate`. Never copy the previous Oracle account's state file here. Back up the state securely; it can contain infrastructure identifiers and sensitive metadata.

## 7. Destroy

`terraform destroy` removes the resources managed by this state. It can delete the VM, boot volume, network and data volume. Back up application data first and inspect the destroy plan carefully.


## Automatic data-disk preparation

Cloud-init waits for the attached 150 GB volume, identifies it by capacity, refuses to format if identification is ambiguous, formats it as ext4 only if it has no filesystem, mounts it persistently at `/data`, and prepares `/data/docker` as Docker's future data directory before Coolify installs Docker.

After provisioning, verify before installing Coolify:

```bash
sudo cat /var/log/prepare-coolify-data-disk.log
lsblk -f
df -h /data
cat /etc/docker/daemon.json
```

Do not install Coolify unless `/data` is mounted from the separate data volume and Docker's `data-root` is `/data/docker`. This is not a backup mechanism.
