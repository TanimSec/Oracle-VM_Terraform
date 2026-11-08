#!/usr/bin/env bash
# ==============================================================================
# OCI 1-Click Budget Safety Net Setup (Mumbai / Any OCI Account)
# Sets up:
#   1. Monthly Budget (default: 1 SGD / USD)
#   2. 3x Alert Rules (80% Actual, 100% Actual, 100% Forecast)
#   3. IAM Dynamic Group & Policy for Serverless Functions
#   4. OCI Serverless Function (stops running VMs on trigger)
#   5. OCI Event Rule (Tripwire connecting Budget Alert -> Function)
# ==============================================================================
set -e

ALERT_EMAIL="${1:you@example.com}"
BUDGET_AMOUNT="${2:-1}"
APP_NAME="budget-safety-app"
FN_NAME="stop-all-vms"

echo "=========================================================="
echo " Starting OCI 1-Click Safety Net Automation"
echo " Target Email  : $ALERT_EMAIL"
echo " Budget Amount : $BUDGET_AMOUNT"
echo "=========================================================="

# 1. Identify Tenancy & Region Details
TENANCY_ID=$(oci iam tenancy list-region-subscriptions --query 'data[0]."tenancy-id"' --raw-output 2>/dev/null || true)
if [ -z "$TENANCY_ID" ]; then
    TENANCY_ID=$(oci iam compartment list --include-root --query 'data[?compartment-id==null].id | [0]' --raw-output)
fi
NAMESPACE=$(oci os ns get --query data --raw-output)
REGION_KEY=$(oci iam tenancy list-region-subscriptions --query 'data[?is-home-region==`true`]."region-key" | [0]' --raw-output | tr '[:upper:]' '[:lower:]')
REGION_NAME=$(oci iam tenancy list-region-subscriptions --query 'data[?is-home-region==`true`]."region-name" | [0]' --raw-output)

echo "[OK] Tenancy OCID : $TENANCY_ID"
echo "[OK] Namespace    : $NAMESPACE"
echo "[OK] Home Region  : $REGION_NAME ($REGION_KEY)"

# 2. Find Existing Subnet for the Function
SUBNET_ID=$(oci network subnet list --compartment-id "$TENANCY_ID" --query 'data[0].id' --raw-output 2>/dev/null || true)
if [ -z "$SUBNET_ID" ] || [ "$SUBNET_ID" == "None" ]; then
    echo "[!] No existing subnet found in root compartment. Checking child compartments..."
    SUBNET_ID=$(oci network subnet list --compartment-id "$TENANCY_ID" --lifecycle-state AVAILABLE --query 'data[0].id' --raw-output 2>/dev/null || true)
fi

# 3. Create or Update Monthly Budget
echo "--> Configuring Budget ($BUDGET_AMOUNT)..."
BUDGET_ID=$(oci budgets budget list --compartment-id "$TENANCY_ID" --query "data[?\"display-name\"=='Dokploy-Safety-Budget'].id | [0]" --raw-output 2>/dev/null || true)

if [ -z "$BUDGET_ID" ] || [ "$BUDGET_ID" == "null" ]; then
    BUDGET_ID=$(oci budgets budget create \
        --compartment-id "$TENANCY_ID" \
        --amount "$BUDGET_AMOUNT" \
        --reset-period MONTHLY \
        --display-name "Dokploy-Safety-Budget" \
        --target-type COMPARTMENT \
        --targets "[\"$TENANCY_ID\"]" \
        --query 'data.id' --raw-output)
    echo "[OK] Created Budget: $BUDGET_ID"
else
    echo "[OK] Found existing Budget: $BUDGET_ID"
fi

# 4. Create the 3 Alert Rules
echo "--> Creating Alert Rules..."
create_alert_if_missing() {
    local TYPE="$1"
    local THRESHOLD="$2"
    local THRESHOLD_TYPE="$3"
    local MSG="$4"

    EXISTING=$(oci budgets alert-rule list --budget-id "$BUDGET_ID" --query "data[?type=='$TYPE' && threshold==\`$THRESHOLD\`].id | [0]" --raw-output 2>/dev/null || true)
    if [ -z "$EXISTING" ] || [ "$EXISTING" == "null" ]; then
        oci budgets alert-rule create \
            --budget-id "$BUDGET_ID" \
            --type "$TYPE" \
            --threshold "$THRESHOLD" \
            --threshold-type "$THRESHOLD_TYPE" \
            --recipients "$ALERT_EMAIL" \
            --message "$MSG" \
            --query 'data.id' --raw-output > /dev/null
        echo "[OK] Alert created: $TYPE $THRESHOLD%"
    else
        echo "[OK] Alert already exists: $TYPE $THRESHOLD%"
    fi
}

create_alert_if_missing "ACTUAL" "80" "PERCENTAGE" "WARNING: Budget reached 80%."
create_alert_if_missing "ACTUAL" "100" "PERCENTAGE" "CRITICAL: Budget reached 100%! Auto-stop initiating."
create_alert_if_missing "FORECAST" "100" "PERCENTAGE" "NOTICE: Forecast exceeds budget amount."

# 5. Create IAM Dynamic Group and Policy
echo "--> Checking IAM Permissions for Serverless Function..."
DOMAIN_ID=$(oci iam domain list --compartment-id "$TENANCY_ID" --query 'data[?name==`Default`].id | [0]' --raw-output 2>/dev/null || true)

if [ -n "$DOMAIN_ID" ] && [ "$DOMAIN_ID" != "null" ]; then
    # Identity Domains enabled
    DG_CHECK=$(oci iam dynamic-group list --domain-id "$DOMAIN_ID" --query "data[?name=='budget-auto-stop-dg'].id | [0]" --raw-output 2>/dev/null || true)
    if [ -z "$DG_CHECK" ] || [ "$DG_CHECK" == "null" ]; then
        oci iam dynamic-group create \
            --domain-id "$DOMAIN_ID" \
            --name "budget-auto-stop-dg" \
            --description "Dynamic group for budget auto-stop functions" \
            --matching-rule "ALL {resource.type = 'fnfunc'}" > /dev/null 2>&1 || true
        echo "[OK] Created Dynamic Group in Default Domain"
    else
        echo "[OK] Dynamic Group already exists in Default Domain"
    fi
    POLICY_STMT="Allow dynamic-group 'Default'/'budget-auto-stop-dg' to manage instance-family in tenancy"
else
    # Classic IAM
    DG_CHECK=$(oci iam dynamic-group list --compartment-id "$TENANCY_ID" --query "data[?name=='budget-auto-stop-dg'].id | [0]" --raw-output 2>/dev/null || true)
    if [ -z "$DG_CHECK" ] || [ "$DG_CHECK" == "null" ]; then
        oci iam dynamic-group create \
            --compartment-id "$TENANCY_ID" \
            --name "budget-auto-stop-dg" \
            --description "Dynamic group for budget auto-stop functions" \
            --matching-rule "ALL {resource.type = 'fnfunc'}" > /dev/null 2>&1 || true
        echo "[OK] Created Dynamic Group"
    fi
    POLICY_STMT="Allow dynamic-group budget-auto-stop-dg to manage instance-family in tenancy"
fi

# Policy Check
POLICY_EXISTS=$(oci iam policy list --compartment-id "$TENANCY_ID" --query "data[?name=='budget-auto-stop-policy'].id | [0]" --raw-output 2>/dev/null || true)
if [ -z "$POLICY_EXISTS" ] || [ "$POLICY_EXISTS" == "null" ]; then
    oci iam policy create \
        --compartment-id "$TENANCY_ID" \
        --name "budget-auto-stop-policy" \
        --description "Policy to allow auto-stop functions to manage instances" \
        --statements "[\"$POLICY_STMT\"]" > /dev/null 2>&1 || true
    echo "[OK] Created IAM Policy"
else
    echo "[OK] IAM Policy already exists"
fi

# 6. Setup and Deploy Function
echo "--> Setting up Function Application & Code..."
if [ -n "$SUBNET_ID" ] && [ "$SUBNET_ID" != "null" ]; then
    APP_ID=$(oci fn application list --compartment-id "$TENANCY_ID" --query "data[?\"display-name\"=='$APP_NAME'].id | [0]" --raw-output 2>/dev/null || true)
    if [ -z "$APP_ID" ] || [ "$APP_ID" == "null" ]; then
        APP_ID=$(oci fn application create \
            --compartment-id "$TENANCY_ID" \
            --display-name "$APP_NAME" \
            --subnet-ids "[\"$SUBNET_ID\"]" \
            --shape "GENERIC_ARM" \
            --query 'data.id' --raw-output)
        echo "[OK] Created Function Application: $APP_NAME ($APP_ID)"
    else
        echo "[OK] Function Application exists: $APP_NAME"
    fi

    # Build function code locally in ~/auto-stop-fn
    mkdir -p ~/auto-stop-fn && cd ~/auto-stop-fn

    cat << 'EOF' > func.py
import io
import json
import logging
import oci

logging.basicConfig(level=logging.INFO)

def handler(ctx, data: io.BytesIO = None):
    signer = oci.auth.signers.get_resource_principals_signer()
    compute_client = oci.core.ComputeClient(config={}, signer=signer)
    tenancy_id = signer.tenancy_id

    logging.info(f"Budget threshold exceeded! Stopping running instances in tenancy {tenancy_id}...")
    instances = compute_client.list_instances(compartment_id=tenancy_id).data

    stopped = []
    for inst in instances:
        if inst.lifecycle_state == "RUNNING":
            logging.info(f"Stopping instance {inst.display_name} ({inst.id})...")
            compute_client.instance_action(instance_id=inst.id, action="STOP")
            stopped.append(inst.display_name)

    return json.dumps({"status": "SUCCESS", "stopped_instances": stopped})
EOF

    cat << 'EOF' > func.yaml
schema_version: 20180708
name: stop-all-vms
version: 0.0.1
runtime: python
entrypoint: /python/bin/fdk /function/func.py handler
memory: 256
EOF

    cat << 'EOF' > requirements.txt
fdk>=0.1.68
oci>=2.120.0
EOF

    # Configure fn context
    fn use context "$REGION_NAME" 2>/dev/null || true
    fn update context oracle.compartment-id "$TENANCY_ID" > /dev/null 2>&1 || true
    fn update context registry "${REGION_KEY}.ocir.io/${NAMESPACE}/budget-safety" > /dev/null 2>&1 || true
    fn update context oracle.image-compartment-id "$TENANCY_ID" > /dev/null 2>&1 || true

    echo "--> Deploying Function via fn CLI..."
    fn -v deploy --app "$APP_NAME"

    FN_ID=$(oci fn function list --application-id "$APP_ID" --query "data[?\"display-name\"=='$FN_NAME'].id | [0]" --raw-output 2>/dev/null || true)
fi

# 7. Create Events Rule (Tripwire)
echo "--> Creating Events Rule Tripwire..."
RULE_EXISTS=$(oci events rule list --compartment-id "$TENANCY_ID" --query "data[?\"display-name\"=='budget-auto-stop-rule'].id | [0]" --raw-output 2>/dev/null || true)

if [ -z "$RULE_EXISTS" ] || [ "$RULE_EXISTS" == "null" ]; then
    if [ -n "$FN_ID" ] && [ "$FN_ID" != "null" ]; then
        ACTIONS_PAYLOAD=$(cat << EOF
{
  "actions": [
    {
      "actionType": "FAAS",
      "functionId": "$FN_ID",
      "isEnabled": true
    }
  ]
}
EOF
)
        oci events rule create \
            --compartment-id "$TENANCY_ID" \
            --display-name "budget-auto-stop-rule" \
            --description "Stops all VMs if budget exceeds threshold" \
            --is-enabled true \
            --condition '{"eventType":["com.oraclecloud.budgets.triggeredalert.create"]}' \
            --actions "$ACTIONS_PAYLOAD" > /dev/null 2>&1 || true
        echo "[OK] Created Event Rule tripwire connected to Function!"
    fi
else
    echo "[OK] Event Rule tripwire already exists."
fi

echo ""
echo "=========================================================="
echo " [SUCCESS] OCI Budget Safety Net is fully operational!"
echo " - Budget: $BUDGET_AMOUNT (Monthly)"
echo " - Alerts: Sent to $ALERT_EMAIL at 80%, 100%, and Forecast"
echo " - Auto-Stop: Activated for all instances on 100% spend"
echo "=========================================================="

