"""Zero-spend kill switch for an OCI Always Free tenancy.

Invoked by an OCI Events rule whenever a budget alert fires. It re-reads the
guard budget and, only if actual spend has reached KILL_THRESHOLD, it:

  1. stops every running compute instance, instance pool and paid Autonomous
     Database in every compartment of every subscribed region,
  2. locks the tenancy down by rewriting the core quota policy so that every
     "set" allowance is removed (nothing new can be created, even free-tier),
  3. sends a summary to the guard's Notifications topic.

It never deletes anything: volumes, buckets and data are left untouched.

Manual invocation payloads (for testing):
  {"mode": "test"}   dry run: reports what it WOULD do, changes nothing
  {"mode": "force"}  run the kill sequence regardless of spend
"""

import datetime
import io
import json
import logging
import os

import oci

log = logging.getLogger("zero-spend-guard")
log.setLevel(logging.INFO)


def _cfg(ctx):
    # Code-only functions receive config as environment variables; the FDK
    # context exposes the same values. Read both, context wins.
    c = dict(os.environ)
    try:
        c.update(dict(ctx.Config() or {}))
    except Exception:
        pass
    return {
        "budget_id": c["BUDGET_ID"],
        "kill_threshold": float(c.get("KILL_THRESHOLD", "0.10")),
        "topic_id": c.get("TOPIC_ID", ""),
        "core_quota_name": c.get("CORE_QUOTA_NAME", "zero-spend-core"),
        "prior_month": c.get("PRIOR_SPEND_MONTH", ""),
        "prior_amount": float(c.get("PRIOR_SPEND_AMOUNT") or 0),
    }


def _payload(data):
    try:
        raw = data.getvalue() if data else b""
        return json.loads(raw) if raw else {}
    except Exception:  # event bodies are JSON, anything else is ignored
        return {}


def _compartments(identity, tenancy_id):
    ids = [tenancy_id]
    comps = oci.pagination.list_call_get_all_results(
        identity.list_compartments, tenancy_id,
        compartment_id_in_subtree=True, access_level="ANY",
        lifecycle_state="ACTIVE").data
    ids += [c.id for c in comps]
    return ids


def _regions(identity, tenancy_id):
    subs = identity.list_region_subscriptions(tenancy_id).data
    return [r.region_name for r in subs if r.status == "READY"]


def _stop_everything(signer, tenancy_id, dry_run):
    identity = oci.identity.IdentityClient({}, signer=signer)
    compartments = _compartments(identity, tenancy_id)
    actions, errors = [], []

    for region in _regions(identity, tenancy_id):
        compute = oci.core.ComputeClient({"region": region}, signer=signer)
        cmgmt = oci.core.ComputeManagementClient({"region": region}, signer=signer)
        adb = oci.database.DatabaseClient({"region": region}, signer=signer)

        for comp in compartments:
            try:
                for inst in oci.pagination.list_call_get_all_results(
                        compute.list_instances, comp).data:
                    if inst.lifecycle_state in ("RUNNING", "STARTING", "PROVISIONING"):
                        actions.append(f"stop instance {inst.display_name} ({region})")
                        if not dry_run:
                            compute.instance_action(inst.id, "STOP")
            except Exception as e:
                errors.append(f"instances {region}/{comp[-8:]}: {e}")

            try:
                for pool in oci.pagination.list_call_get_all_results(
                        cmgmt.list_instance_pools, comp).data:
                    if pool.lifecycle_state in ("RUNNING", "SCALING", "STARTING"):
                        actions.append(f"stop instance pool {pool.display_name} ({region})")
                        if not dry_run:
                            cmgmt.stop_instance_pool(pool.id)
            except Exception as e:
                errors.append(f"pools {region}/{comp[-8:]}: {e}")

            try:
                for db in oci.pagination.list_call_get_all_results(
                        adb.list_autonomous_databases, comp).data:
                    if db.lifecycle_state == "AVAILABLE" and not db.is_free_tier:
                        actions.append(f"stop autonomous db {db.display_name} ({region})")
                        if not dry_run:
                            adb.stop_autonomous_database(db.id)
            except Exception as e:
                errors.append(f"adb {region}/{comp[-8:]}: {e}")

    return actions, errors


def _lockdown(signer, tenancy_id, quota_name, dry_run):
    """Strip every 'set' allowance from the core quota so all paid families stay zeroed."""
    quotas = oci.limits.QuotasClient({}, signer=signer)
    matches = [q for q in quotas.list_quotas(tenancy_id, name=quota_name).data]
    if not matches:
        return f"core quota '{quota_name}' not found, no lockdown applied"
    q = quotas.get_quota(matches[0].id).data
    locked = [s for s in q.statements if not s.strip().lower().startswith("set ")]
    if locked == q.statements:
        return "core quota already locked down"
    if not dry_run:
        quotas.update_quota(q.id, oci.limits.models.UpdateQuotaDetails(
            statements=locked,
            description="LOCKED DOWN by zero-spend-guard kill switch. Re-run terraform apply to restore."))
    return f"lockdown: removed {len(q.statements) - len(locked)} allowance(s) from quota '{quota_name}'"


def _notify(signer, topic_id, title, body):
    if not topic_id:
        return
    try:
        ons = oci.ons.NotificationDataPlaneClient({}, signer=signer)
        ons.publish_message(topic_id, oci.ons.models.MessageDetails(title=title[:255], body=body[:60000]))
    except Exception as e:
        log.error("notification failed: %s", e)


def handler(ctx, data: io.BytesIO = None):
    cfg = _cfg(ctx)
    payload = _payload(data)
    mode = payload.get("mode", "event")
    dry_run = mode == "test"

    signer = oci.auth.signers.get_resource_principals_signer()
    tenancy_id = signer.tenancy_id

    budgets = oci.budget.BudgetClient({}, signer=signer)
    budget = budgets.get_budget(cfg["budget_id"]).data
    month_spend = float(budget.actual_spend or 0)
    this_month = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m")
    prior = cfg["prior_amount"] if cfg["prior_month"] == this_month else 0.0
    spend = month_spend - prior  # spend since the guard was armed
    tripped = spend >= cfg["kill_threshold"] or mode == "force"

    result = {
        "mode": mode,
        "budget": budget.display_name,
        "month_spend": month_spend,
        "prior_spend_excluded": prior,
        "new_spend": round(spend, 4),
        "kill_threshold": cfg["kill_threshold"],
        "tripped": tripped,
    }
    log.info("budget %s month_spend=%.4f prior=%.2f new=%.4f threshold=%.2f mode=%s",
             budget.display_name, month_spend, prior, spend, cfg["kill_threshold"], mode)

    if not tripped and not dry_run:
        result["action"] = "none (below kill threshold)"
        return json.dumps(result)

    actions, errors = _stop_everything(signer, tenancy_id, dry_run)
    lock_msg = _lockdown(signer, tenancy_id, cfg["core_quota_name"], dry_run)
    result.update({"dry_run": dry_run, "actions": actions, "lockdown": lock_msg, "errors": errors})

    if not dry_run:
        _notify(
            signer, cfg["topic_id"],
            f"OCI ZERO-SPEND KILL SWITCH FIRED: spend {spend:.2f} >= {cfg['kill_threshold']:.2f}",
            json.dumps(result, indent=2))
    log.info(json.dumps(result))
    return json.dumps(result)
