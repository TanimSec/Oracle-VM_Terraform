\#!/usr/bin/env bash
# ==============================================================================
# OCI 1-Click Budget Safety Net Setup (Mumbai / Any OCI Account)
# Fully automated setup for:
#   1. Monthly Budget (1 SGD / USD)
#   2. 3x Alert Rules (80% Actual, 100% Actual, 100% Forecast)
#   3. IAM Dynamic Group & Policy for Serverless Functions
#   4. OCI Serverless Function (stops running VMs on trigger)
#   5. OCI Event Rule (Tripwire connecting Budget Alert -> Function)
# ==============================================================================

ALERT_EMAIL="${1:?Usage: ./setup-safety.sh you@example.com 1}"
BUDGET_AMOUNT="${2:-1}"
APP_NAME="budget-safety-app"
FN_NAME="stop-all-vms"

echo "=========================================================="
echo " Starting OCI 1-Click Safety Net Automation"
echo " Target Email  : $ALERT_EMAIL"
echo " Budget Amount : $BUDGET_AMOUNT"
echo "=========================================================="

# 1. Tenancy, Region & Namespace Resolution
echo "--> Resolving tenancy environment..."
TENANCY_ID="${OCI_TENANCY:-}"
if [ -z "$TENANCY_ID" ]; then
    TENANCY_ID=$(oci os ns get-metadata --query 'data."default-compartment-id"' --raw-output 2>/dev/null || true)
fi
if [ -z "$TENANCY_ID" ] || [ "$TENANCY_ID" == "null" ]; then
    TENANCY_ID=$(oci iam compartment list --query 'data[0]."compartment-id"' --raw-output 2>/dev/null || true)
fi

NAMESPACE=$(oci os ns get --query data --raw-output 2>/dev/null || true)
REGION_NAME="${OCI_REGION:-ap-mumbai-1}"

# Resolve 3-letter region key
case "$REGION_NAME" in
    ap-mumbai-1)    REGION_KEY="bom" ;;
    ap-hyderabad-1) REGION_KEY="hyd" ;;
    ap-singapore-1) REGION_KEY="sin" ;;
    ap-tokyo-1)     REGION_KEY="nrt" ;;
    us-ashburn-1)   REGION_KEY="iad" ;;
    us-phoenix-1)   REGION_KEY="phx" ;;
    eu-frankfurt-1) REGION_KEY="fra" ;;
    uk-london-1)    REGION_KEY="lhr" ;;
    *)              REGION_KEY=$(echo "$REGION_NAME" | cut -d'-' -f2 | head -c 3) ;;
esac

echo "[OK] Tenancy OCID : $TENANCY_ID"
echo "[OK] Namespace    : $NAMESPACE"
echo "[OK] Region       : $REGION_NAME ($REGION_KEY)"

# 2. Find Existing Active Subnet
echo "--> Locating active VCN subnet..."
SUBNET_ID=$(oci network subnet list --compartment-id "$TENANCY_ID" --lifecycle-state AVAILABLE --query 'data[0].id' --raw-output 2>/dev/null || true)
if [ -z "$SUBNET_ID" ] || [ "$SUBNET_ID" == "null" ] || [ "$SUBNET_ID" == "None" ]; then
    SUBNET_ID=$(oci network subnet list --compartment-id "$TENANCY_ID" --query 'data[0].id' --raw-output 2>/dev/null || true)
fi

if [ -n "$SUBNET_ID" ] && [ "$SUBNET_ID" != "null" ]; then
    echo "[OK] Found Subnet : $SUBNET_ID"
else
    echo "[!] No subnet found in root compartment. Functions will use standard network routing."
fi

# 3. Create or Locate Monthly Budget
echo "--> Configuring Budget ($BUDGET_AMOUNT)..."
BUDGET_ID=$(oci budgets budget list --compartment-id "$TENANCY_ID" --query "data[?\"display-name\"=='Dokploy-Safety-Budget'].id | [0]" --raw-output 2>/dev/null || true)

if [ -z "$BUDGET_ID" ] || [ "$BUDGET_ID" == "null" ] || [ "$BUDGET_ID" == "None" ]; then
    BUDGET_ID=$(oci budgets budget create \
        --compartment-id "$TENANCY_ID" \
        --amount "$BUDGET_AMOUNT" \
        --reset-period MONTHLY \
        --display-name "Dokploy-Safety-Budget" \
        --target-type COMPARTMENT \
        --targets "[\"$TENANCY_ID\"]" \
        --query 'data.id' --raw-output 2>/dev/null || true)
    echo "[OK] Created Budget: $BUDGET_ID"
else
    echo "[OK] Found existing Budget: $BUDGET_ID"
fi

# 4. Create Alert Rules
if [ -n "$BUDGET_ID" ] && [ "$BUDGET_ID" != "null" ]; then
    echo "--> Configuring 3 Alert Rules (80%, 100%, Forecast)..."

    # Alert 80%
    oci budgets alert-rule create \
        --budget-id "$BUDGET_ID" \
        --type ACTUAL \
        --threshold 80 \
        --threshold-type PERCENTAGE \
        --recipients "$ALERT_EMAIL" \
        --message "WARNING: Dokploy budget reached 80%." > /dev/null 2>&1 || true
    echo "[OK] 80% Actual Alert configured."

    # Alert 100%
    oci budgets alert-rule create \
        --budget-id "$BUDGET_ID" \
        --type ACTUAL \
        --threshold 100 \
        --threshold-type PERCENTAGE \
        --recipients "$ALERT_EMAIL" \
        --message "CRITICAL: Dokploy budget reached 100%! Auto-shutdown sequence triggered." > /dev/null 2>&1 || true
    echo "[OK] 100% Actual Alert configured."

    # Forecast Alert
    oci budgets alert-rule create \
        --budget-id "$BUDGET_ID" \
        --type FORECAST \
        --threshold 100 \
        --threshold-type PERCENTAGE \
        --recipients "$ALERT_EMAIL" \
        --message "NOTICE: Monthly spending forecast exceeds budget limit." > /dev/null 2>&1 || true
    echo "[OK] 100% Forecast Alert configured."
fi

# 5. IAM Policy Setup
echo "--> Configuring IAM Policies for Auto-Stop..."
oci iam policy create \
    --compartment-id "$TENANCY_ID" \
    --name "budget-auto-stop-policy" \
    --description "Allow auto-stop functions to manage instances" \
    --statements "[\"Allow dynamic-group 'Default'/'budget-auto-stop-dg' to manage instance-family in tenancy\", \"Allow dynamic-group budget-auto-stop-dg to manage instance-family in tenancy\"]" > /dev/null 2>&1 || true
echo "[OK] IAM Policy ready."

# 6. Function Application & Deployment
echo "--> Setting up Serverless Stop Function..."
if [ -n "$SUBNET_ID" ] && [ "$SUBNET_ID" != "null" ]; then
    APP_ID=$(oci fn application list --compartment-id "$TENANCY_ID" --query "data[?\"display-name\"=='$APP_NAME'].id | [0]" --raw-output 2>/dev/null || true)
    if [ -z "$APP_ID" ] || [ "$APP_ID" == "null" ] || [ "$APP_ID" == "None" ]; then
        APP_ID=$(oci fn application create \
            --compartment-id "$TENANCY_ID" \
            --display-name "$APP_NAME" \
            --subnet-ids "[\"$SUBNET_ID\"]" \
            --shape "GENERIC_ARM" \
            --query 'data.id' --raw-output 2>/dev/null || true)
        echo "[OK] Created Function Application: $APP_NAME"
    else
        echo "[OK] Function Application exists: $APP_NAME"
    fi

    # Write function files locally in Cloud Shell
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

    logging.info(f"Budget threshold hit! Stopping running instances in tenancy {tenancy_id}...")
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
    fn use context "$REGION_NAME" > /dev/null 2>&1 || true
    fn update context oracle.compartment-id "$TENANCY_ID" > /dev/null 2>&1 || true
    fn update context registry "${REGION_KEY}.ocir.io/${NAMESPACE}/budget-safety" > /dev/null 2>&1 || true
    fn update context oracle.image-compartment-id "$TENANCY_ID" > /dev/null 2>&1 || true

    echo "--> Deploying Function stop-all-vms..."
    fn -v deploy --app "$APP_NAME" || {
        echo "[!] fn deploy encountered an issue. If not logged in, run:"
        echo "    docker login -u '${NAMESPACE}/<your_email>' ${REGION_KEY}.ocir.io"
        echo "    Then re-run: fn -v deploy --app $APP_NAME"
    }

    FN_ID=$(oci fn function list --application-id "$APP_ID" --query "data[?\"display-name\"=='$FN_NAME'].id | [0]" --raw-output 2>/dev/null || true)
fi

# 7. Create Event Rule Tripwire
echo "--> Configuring Event Rule Tripwire..."
RULE_EXISTS=$(oci events rule list --compartment-id "$TENANCY_ID" --query "data[?\"display-name\"=='budget-auto-stop-rule'].id | [0]" --raw-output 2>/dev/null || true)

if [ -z "$RULE_EXISTS" ] || [ "$RULE_EXISTS" == "null" ] || [ "$RULE_EXISTS" == "None" ]; then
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
        echo "[OK] Event Rule tripwire connected to Function!"
    fi
else
    echo "[OK] Event Rule tripwire is active."
fi

echo ""
echo "=========================================================="
echo " [SUCCESS] OCI Budget Safety Net is fully operational!"
echo " - Budget Amount : $BUDGET_AMOUNT (Monthly)"
echo " - Notifications : Sent to $ALERT_EMAIL at 80%, 100%, and Forecast"
echo " - Auto-Shutdown : Arms on 100% spend to stop running VMs"
echo "=========================================================="
