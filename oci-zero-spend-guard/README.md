# OCI Zero-Spend Guard

Keeps an Oracle Cloud **Pay-As-You-Go** tenancy inside the Always Free tier.
If anything does start costing money, everything billable is shut down
automatically at **10 cents**.

Upgrading to PAYG removes the safety rail of the free tier: OCI raises your
service limits (e.g. 250 Ampere cores) and simply bills anything above the
Always Free allowance. Budgets alone cannot prevent that, because they only
report spend *after* it happens, hours later. So this guard uses three layers.

```
            ┌────────────────────────── Layer 1: PREVENT ───────────────────────────┐
 create  ──▶│ Compartment quotas: paid services = 0, free services = free allowance │──▶ rejected
 resource   └────────────────────────────────────────────────────────────────────────┘
                                   (anything that still costs money…)
            ┌────────────────────────── Layer 2: DETECT ────────────────────────────┐
            │ Monthly budget, absolute thresholds                                    │
            │   ≥ 0.01 → warning email   ≥ 0.10 → kill   forecast ≥ 0.10 → email     │
            └───────────────────────────────┬────────────────────────────────────────┘
                                            │ budget alert event
            ┌────────────────────────── Layer 3: RESPOND ───────────────────────────┐
            │ Events rule ─▶ kill-switch Function (private subnet + service gateway)│
            │   re-reads budget; if spend ≥ kill_threshold:                          │
            │   • stop every VM / instance pool / paid Autonomous DB, all regions    │
            │   • lock down: strip every "set" allowance from the core quota         │
            │   • email a report via Notifications                                   │
            └────────────────────────────────────────────────────────────────────────┘
```

Everything the guard itself uses is free: quotas, budgets, Events,
Notifications (1,000 emails/month), Functions (2M invocations/month), Logging
(10 GB/month), VCN + Service Gateway (no charge), and a few MB of Object
Storage for the code archive.

## Always Free allowances enforced (Oracle docs, November 2026)

| Resource | Always Free | Quota set here |
|---|---|---|
| Ampere A1 compute | 2 OCPU, 12 GB RAM total (cut from 4/24 in 2026) | `compute-core` `standard-a1-core-count = 2`, `compute-memory` `standard-a1-memory-count = 12` |
| Other compute shapes, GPUs, dedicated hosts, custom images | — | 0 (E2.1.Micro too: its boot volume would exceed 200 GB) |
| Block volume (boot + block) | 200 GB, 5 backups | `total-storage-gb = 200`, `backup-count = 5`, replicas 0 |
| Object Storage | 10 GB per tier on paid accounts | `storage-bytes = 10 GB` total |
| Load balancer | 1 flexible @ 10 Mbps | `lb-flexible-count = 1`, bandwidth 10, other shapes 0 |
| Network load balancer | 1 | 1 |
| Autonomous Database | 2 Always Free | `adb-free-count = 2`, all paid DB = 0 |
| Connector Hub / APM | 2 connectors / free domain | 2 / 1 free domain |
| Regions | home region only | `subscribed-region-count = 0` (blocks new subscriptions; home region unaffected) |
| Vault | default virtual vault free | private vaults, HSM clusters, external vaults = 0 |
| Every other quota-capable paid service (~80 families: OKE, file storage, MySQL, NoSQL, GoldenGate, AI services, streaming, VPN, FastConnect, WAF, …) | — | 0 |

Left untouched because they are free and/or needed: identity, compartments,
limits, VCN, DNS, Events, Notifications, Functions, Logging, Cloud Shell,
Bastion, Cloud Guard, Resource Manager, Email Delivery, and similar.

**Not enforceable by quota:** outbound data transfer (10 TB/month free) and
Email Delivery volume. Those are covered by layers 2 and 3.

## Deploy

Requirements: Terraform ≥ 1.5, a local Python with `pip` (to vendor the OCI SDK
for Linux), and an OCI API key for a tenancy administrator.

```powershell
cd oci-zero-spend-guard
Copy-Item terraform.tfvars.example terraform.tfvars   # fill it in (gitignored)

python build/package.py      # -> build/function.zip (Linux x86_64 deps, no Docker)
terraform init

# OCI allows ONE budget per target compartment. If the tenancy already has a
# budget on the root compartment, adopt it instead of creating a second one:
terraform import oci_budget_budget.guard <existing budget OCID>

terraform apply
```

The function is deployed as an OCI Functions *code-only* function on the
managed `python312.ol9` runtime: the zip goes to a private bucket and the
function loads it from there. No container image, registry or Docker needed.

Then **click the confirmation link** in the "OCI Notifications" email, otherwise
kill-switch reports are not delivered. Budget alert emails don't need confirming.

### Test the kill switch without stopping anything

From OCI Cloud Shell (it has the `oci` CLI preinstalled):

```bash
# dry run: lists what it WOULD stop and lock, changes nothing
oci fn function invoke --function-id <function_id output> --file - --body '{"mode":"test"}'
```

`{"mode":"force"}` runs the real kill sequence regardless of spend.

## When the kill switch fires

1. You get the budget email plus a "KILL SWITCH FIRED" report listing what was stopped.
2. Find the cause: Billing → Cost Analysis, grouped by service/SKU.
3. Remove the billable resource. **The guard never deletes anything**: stopped
   VMs still keep their volumes, and storage over 200 GB keeps billing until you
   delete it.
4. Re-arm: in `terraform.tfvars` set `prior_spend_month` to the current month
   (`YYYY-MM`) and `prior_spend_amount` to the spend shown on the
   `zero-spend-guard` budget, then `terraform apply`. That adds carry-over alert
   rules at prior + 0.01 / prior + 0.10 for the rest of the month, and restores
   the quota allowances the lockdown removed. Then start your VMs again.

### Arming in a month that already has spend

OCI alert rules fire once per budget period, when the threshold is first
crossed. If this month's spend is already above 0.10 (as it was when this guard
was first armed: SG$1.94 from a leftover volume), the plain rules have already
fired and would stay silent. Setting `prior_spend_month`/`prior_spend_amount`
fixes that. In other months the carry-over rules are harmless leftovers, so set
the amount back to `0` whenever convenient.

> Why not a single-use (cumulative) budget? It would avoid the carry-over, but
> OCI rejected `SINGLE_USE` budgets for this tenancy (`400 Unable to process
> JSON input`), so the guard uses the standard monthly budget.

## Limitations (read these)

- **Cost data is delayed.** OCI computes spend a few times a day, so the kill
  switch reacts hours after a charge starts. Expect a real-world worst case of
  well under SGD 1, not exactly 0.10. Quotas (layer 1) are what make spend
  impossible in the first place.
- **Stopping doesn't stop storage billing.** Only deleting does, and that is
  deliberately left to you.
- Quotas don't affect resources that already exist; they block new ones.
- A lockdown blocks creating even free resources until you re-arm.
