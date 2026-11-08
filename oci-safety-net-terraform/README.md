# OCI Always Free Budget & Auto-Stop Safety Net

Automated safety infrastructure for Oracle Cloud Infrastructure (OCI). Guarantees that any accidental resource over-provisioning or outbound bandwidth spike will immediately alert you and trigger shutdown actions before exceeding your set spending cap (e.g. 1 SGD or 1 USD).

---

## What This Protects

1. **Monthly Budget Enforcement:** Configured at **1 SGD / USD** (or custom amount).
2. **Three-Tier Warning System:**
   - **80% Actual:** Early warning email.
   - **100% Actual:** Critical threshold alert.
   - **100% Forecast:** Warns before the billing cycle ends if trend exceeds 1 SGD.
3. **Automated Event Tripwire:** Connects the OCI Budgets `TriggeredAlert - Create` event directly to notification topics and auto-stop actions.
4. **IAM Permissions:** Pre-configures Dynamic Groups and Policies so serverless functions can issue graceful `STOP` commands to compute instances.

---

## Option 2: 1-Click Cloud Shell Script (For existing active accounts)

If your instances and VCNs are already running (e.g. in your Mumbai tenancy), simply run this in your **Cloud Shell**:

```bash
# 1. Download or paste setup-safety.sh into Cloud Shell
curl -sSL https://raw.githubusercontent.com/.../setup-safety.sh -o setup-safety.sh
chmod +x setup-safety.sh

# 2. Run with your email and budget:
./setup-safety.sh you@example.com 1
```

The script automatically detects your tenancy OCID, home region, namespace, and active subnet, then configures all budgets, alert rules, policies, and the stop-function with zero manual steps.

---

## Option 1: Full Terraform Automation (For future / clean deployments)

To deploy the entire safety net via Terraform:

```powershell
cd C:\Projects\oracle\Oracle-VM_Terraform\oci-safety-net-terraform

# Copy and fill in your OCI credentials
Copy-Item terraform.tfvars.example terraform.tfvars
notepad terraform.tfvars

# Deploy
terraform init
terraform plan
terraform apply -auto-approve
```

