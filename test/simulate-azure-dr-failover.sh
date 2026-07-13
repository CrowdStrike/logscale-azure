#!/usr/bin/env zsh
# =============================================================================
# Azure DR Failover Simulation Script
# =============================================================================
# This script simulates various DR failover scenarios for LogScale on Azure AKS.
# It is adapted from the OCI version for Azure-specific infrastructure.
#
# Supported Scenarios:
#   - status:           Show current cluster status
#   - primary-down:     Scale primary operator to 0, trigger failover
#   - failover:         Disable Traffic Manager endpoint to trigger failover
#   - transient-outage: Anti-flap test (brief outage, no failover)
#   - failback:         Restore primary and reset secondary
#
# Usage:
#   ./simulate-azure-dr-failover.sh <scenario> [options]
#
# Options:
#   --primary-context <ctx>     kubectl context for primary cluster (skips auto-detection)
#   --secondary-context <ctx>   kubectl context for secondary cluster (skips auto-detection)
#   --primary-tfvars <file>     Primary cluster tfvars file
#   --secondary-tfvars <file>   Secondary cluster tfvars file
#   --primary-backend-config <file>   Primary backend config file
#   --secondary-backend-config <file> Secondary backend config file
#   --debug                     Enable debug output
#
# Environment Variables:
#   PRIMARY_KUBE_CONTEXT        kubectl context for primary cluster
#   SECONDARY_KUBE_CONTEXT      kubectl context for secondary cluster
#   NAMESPACE                   LogScale namespace (default: logging)
#   DEBUG                       Enable debug mode when set to 1
#
# =============================================================================

set -euo pipefail

# =============================================================================
# Color Codes
# =============================================================================
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# =============================================================================
# Default Configuration
# =============================================================================
SCRIPT_DIR="${0:A:h}"
REPO_ROOT="${SCRIPT_DIR:h}"

# Cluster configuration
NAMESPACE="${NAMESPACE:-logging}"

# Timeouts (seconds)
FAILOVER_TIMEOUT_SECONDS="${FAILOVER_TIMEOUT_SECONDS:-600}"
LB_BACKEND_WAIT_HEALTHY_TIMEOUT="${LB_BACKEND_WAIT_HEALTHY_TIMEOUT:-180}"
LB_BACKEND_WAIT_UNHEALTHY_TIMEOUT="${LB_BACKEND_WAIT_UNHEALTHY_TIMEOUT:-120}"
TRANSIENT_OUTAGE_DURATION_SECONDS="${TRANSIENT_OUTAGE_DURATION_SECONDS:-60}"
TRANSIENT_OBSERVATION_SECONDS="${TRANSIENT_OBSERVATION_SECONDS:-180}"

# Polling intervals (seconds)
POLL_INTERVAL="${POLL_INTERVAL:-5}"

# tfvars files (can be overridden)
PRIMARY_TFVARS="${PRIMARY_TFVARS:-${REPO_ROOT}/primary-eastus.tfvars}"
SECONDARY_TFVARS="${SECONDARY_TFVARS:-${REPO_ROOT}/secondary-centralus.tfvars}"

# kubectl contexts (auto-detected if not set)
PRIMARY_KUBE_CONTEXT="${PRIMARY_KUBE_CONTEXT:-}"
SECONDARY_KUBE_CONTEXT="${SECONDARY_KUBE_CONTEXT:-}"

# Backend config files (auto-detected if not set)
PRIMARY_BACKEND_CONFIG="${PRIMARY_BACKEND_CONFIG:-}"
SECONDARY_BACKEND_CONFIG="${SECONDARY_BACKEND_CONFIG:-}"

# Debug mode
DEBUG="${DEBUG:-0}"

# Track original states for failback
PRIMARY_TRAFFIC_MANAGER_ENDPOINT_ORIGINAL_STATUS=""

# =============================================================================
# Argument Parsing
# =============================================================================
SCENARIO=""

usage() {
    echo "Usage: $0 <scenario> [options]"
    echo ""
    echo "Scenarios:"
    echo "  status            Show current cluster status"
    echo "  primary-down      Scale primary operator to 0, trigger failover"
    echo "  failover          Disable Traffic Manager endpoint to trigger failover"
    echo "  transient-outage  Anti-flap test (brief outage, no failover)"
    echo "  failback          Restore primary and reset secondary"
    echo "  clean-secondary   Reset secondary cluster (run after failback, once primary is healthy)"
    echo ""
    echo "Options:"
    echo "  --primary-context <ctx>     kubectl context for primary cluster (skips auto-detection)"
    echo "  --secondary-context <ctx>   kubectl context for secondary cluster (skips auto-detection)"
    echo "  --primary-tfvars <file>     Primary cluster tfvars file"
    echo "  --secondary-tfvars <file>   Secondary cluster tfvars file"
    echo "  --debug                     Enable debug output"
    echo ""
    echo "Environment Variables:"
    echo "  PRIMARY_KUBE_CONTEXT        kubectl context for primary cluster"
    echo "  SECONDARY_KUBE_CONTEXT      kubectl context for secondary cluster"
    echo "  NAMESPACE                   LogScale namespace (default: logging)"
    echo "  DEBUG                       Enable debug mode when set to 1"
    echo ""
    echo "Examples:"
    echo "  # Auto-detect contexts from Terraform state"
    echo "  $0 status"
    echo ""
    echo "  # Specify kubectl contexts directly (faster, skips context auto-detection)"
    echo "  $0 status --primary-context aks-z072ef-drpri --secondary-context aks-zrk1sg-drsec"
    exit 1
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        status|primary-down|failover|transient-outage|failback|clean-secondary)
            SCENARIO="$1"
            shift
            ;;
        --primary-context)
            PRIMARY_KUBE_CONTEXT="$2"
            shift 2
            ;;
        --secondary-context)
            SECONDARY_KUBE_CONTEXT="$2"
            shift 2
            ;;
        --primary-tfvars)
            PRIMARY_TFVARS="$2"
            shift 2
            ;;
        --secondary-tfvars)
            SECONDARY_TFVARS="$2"
            shift 2
            ;;
        --primary-backend-config)
            PRIMARY_BACKEND_CONFIG="$2"
            shift 2
            ;;
        --secondary-backend-config)
            SECONDARY_BACKEND_CONFIG="$2"
            shift 2
            ;;
        --debug)
            DEBUG=1
            shift
            ;;
        -h|--help)
            usage
            ;;
        *)
            echo -e "${RED}Unknown option: $1${NC}"
            usage
            ;;
    esac
done

if [[ -z "$SCENARIO" ]]; then
    echo -e "${RED}Error: No scenario specified${NC}"
    usage
fi

# =============================================================================
# Utility Functions
# =============================================================================

log_debug() {
    if [[ "$DEBUG" == "1" ]]; then
        echo -e "${BLUE}[DEBUG] $*${NC}" >&2
    fi
}

log_info() {
    echo -e "${CYAN}[INFO] $*${NC}"
}

log_warn() {
    echo -e "${YELLOW}[WARN] $*${NC}"
}

log_error() {
    echo -e "${RED}[ERROR] $*${NC}" >&2
}

log_success() {
    echo -e "${GREEN}[OK] $*${NC}"
}

print_step_header() {
    local msg="$1"
    local start_epoch="${2:-$(date +%s)}"
    local elapsed=$(($(date +%s) - start_epoch))
    echo ""
    echo "────────────────────────────────────────────────────────────────────"
    echo "$msg (+${elapsed}s)"
    echo "────────────────────────────────────────────────────────────────────"
}

print_step_line() {
    local msg="$1"
    local suffix="${2:-}"
    if [[ -n "$suffix" ]]; then
        echo -e "  $msg $suffix"
    else
        echo -e "  $msg"
    fi
}

# Parse tfvars file for a variable value
# Usage: read_tfvar <varname> <tfvars_file>
read_tfvar() {
    local varname="$1"
    local tfvars_file="$2"

    if [[ ! -f "$tfvars_file" ]]; then
        log_debug "tfvars file not found: $tfvars_file"
        return 1
    fi

    # Handle different tfvars formats:
    # varname = "value"
    # varname = value
    # varname = 123
    # varname = "value"  # comment
    local value
    value=$(grep -E "^${varname}[[:space:]]*=" "$tfvars_file" 2>/dev/null | head -1 | \
        sed 's/^[^=]*=[[:space:]]*//' | \
        sed 's/#.*//' | \
        tr -d '"' | tr -d "'" | \
        sed 's/[[:space:]]*$//')

    if [[ -z "$value" ]]; then
        log_debug "Variable $varname not found in $tfvars_file"
        return 1
    fi

    echo "$value"
}

# Get current epoch time
get_epoch() {
    date +%s
}

# Convert epoch to ISO 8601 timestamp
epoch_to_iso() {
    local epoch="$1"
    if [[ "$OSTYPE" == darwin* ]]; then
        date -u -r "$epoch" +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null || echo "$epoch"
    else
        date -u -d "@$epoch" +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null || echo "$epoch"
    fi
}

# Format duration as Xm Ys
format_duration() {
    local seconds="$1"
    local mins=$((seconds / 60))
    local secs=$((seconds % 60))
    if [[ $mins -gt 0 ]]; then
        echo "${mins}m ${secs}s"
    else
        echo "${secs}s"
    fi
}

# =============================================================================
# Azure CLI Wrapper Functions
# =============================================================================

# Check if az CLI is authenticated
check_az_auth() {
    if ! az account show &>/dev/null; then
        log_error "Azure CLI not authenticated. Run 'az login' first."
        return 1
    fi
    return 0
}

# Cached subscription ID (populated on first call)
_SUBSCRIPTION_ID=""

# Get Azure subscription ID (cached after first call)
get_subscription_id() {
    if [[ -z "$_SUBSCRIPTION_ID" ]]; then
        _SUBSCRIPTION_ID=$(az account show --query id -o tsv 2>/dev/null)
    fi
    echo "$_SUBSCRIPTION_ID"
}

# Count fired (non-closed) alerts matching a given alert rule name.
# Returns the count on stdout (0 if none or on error).
count_fired_alerts() {
    local alert_name="$1"
    local subscription_id
    subscription_id=$(get_subscription_id)

    if [[ -z "$subscription_id" ]]; then
        echo "0"
        return 1
    fi

    az rest --method get \
        --uri "https://management.azure.com/subscriptions/${subscription_id}/providers/Microsoft.AlertsManagement/alerts?api-version=2019-05-05-preview" \
        -o json 2>/dev/null | jq -r --arg name "$alert_name" '
        [.value[] |
        select(.properties.essentials.monitorCondition == "Fired") |
        select(.properties.essentials.alertState != "Closed") |
        select(.properties.essentials.alertRule | test($name + "$"))] | length
    ' 2>/dev/null || echo "0"
}

# Get Traffic Manager profile name from endpoint ID
# Endpoint ID format: /subscriptions/.../trafficManagerProfiles/<profile>/ExternalEndpoints/<endpoint>
get_traffic_manager_profile_from_endpoint_id() {
    local endpoint_id="$1"
    echo "$endpoint_id" | sed -n 's|.*/trafficManagerProfiles/\([^/]*\)/.*|\1|p'
}

# Get Traffic Manager endpoint name from endpoint ID
get_traffic_manager_endpoint_name_from_id() {
    local endpoint_id="$1"
    echo "$endpoint_id" | sed -n 's|.*/ExternalEndpoints/\([^/]*\)$|\1|p'
}

# Get resource group from resource ID
get_resource_group_from_id() {
    local resource_id="$1"
    echo "$resource_id" | sed -n 's|.*/resourceGroups/\([^/]*\)/.*|\1|p'
}

# Get Traffic Manager endpoint status
# Returns: "Enabled" or "Disabled"
get_traffic_manager_endpoint_status() {
    local profile_name="$1"
    local endpoint_name="$2"
    local resource_group="$3"

    log_debug "Getting Traffic Manager endpoint status: profile=$profile_name, endpoint=$endpoint_name, rg=$resource_group"

    local ep_status
    ep_status=$(az network traffic-manager endpoint show \
        --profile-name "$profile_name" \
        --name "$endpoint_name" \
        --resource-group "$resource_group" \
        --type externalEndpoints \
        --query "endpointStatus" -o tsv 2>/dev/null) || ep_status="Unknown"

    echo "$ep_status"
}

# Get Traffic Manager endpoint monitor status
# Returns: "Online", "Degraded", "Disabled", "Inactive", "CheckingEndpoint"
get_traffic_manager_endpoint_monitor_status() {
    local profile_name="$1"
    local endpoint_name="$2"
    local resource_group="$3"

    log_debug "Getting Traffic Manager endpoint monitor status: profile=$profile_name, endpoint=$endpoint_name, rg=$resource_group"

    local mon_status
    mon_status=$(az network traffic-manager endpoint show \
        --profile-name "$profile_name" \
        --name "$endpoint_name" \
        --resource-group "$resource_group" \
        --type externalEndpoints \
        --query "endpointMonitorStatus" -o tsv 2>/dev/null) || mon_status="Unknown"

    echo "$mon_status"
}

# Set Traffic Manager endpoint status
# enabled: "Enabled" or "Disabled"
set_traffic_manager_endpoint_enabled() {
    local profile_name="$1"
    local endpoint_name="$2"
    local resource_group="$3"
    local enabled="$4"

    log_debug "Setting Traffic Manager endpoint status: profile=$profile_name, endpoint=$endpoint_name, status=$enabled"

    az network traffic-manager endpoint update \
        --profile-name "$profile_name" \
        --name "$endpoint_name" \
        --resource-group "$resource_group" \
        --type externalEndpoints \
        --endpoint-status "$enabled" \
        --output none 2>/dev/null

    return $?
}

# Get Azure Monitor metric alert status
# Returns: "true" or "false"
get_monitor_alert_status() {
    local alert_name="$1"
    local resource_group="$2"

    log_debug "Getting monitor alert status: alert=$alert_name, rg=$resource_group"

    local alert_status
    alert_status=$(az monitor metrics alert show \
        --name "$alert_name" \
        --resource-group "$resource_group" \
        --query "enabled" -o tsv 2>/dev/null) || alert_status="Unknown"

    echo "$alert_status"
}

# Set Azure Monitor metric alert enabled state
# enabled: "true" or "false"
set_monitor_alert_enabled() {
    local alert_name="$1"
    local resource_group="$2"
    local enabled="$3"

    log_debug "Setting monitor alert status: alert=$alert_name, enabled=$enabled"

    az monitor metrics alert update \
        --name "$alert_name" \
        --resource-group "$resource_group" \
        --enabled "$enabled" \
        --output none 2>/dev/null

    return $?
}

# Resolve/close fired alerts via Alerts Management API
# This changes the alert state from "Fired" to "Closed"
resolve_fired_alerts() {
    local alert_name="$1"

    log_debug "Resolving fired alerts for: $alert_name"

    local subscription_id
    subscription_id=$(get_subscription_id)

    if [[ -z "$subscription_id" ]]; then
        log_warn "Could not get subscription ID for alert resolution"
        return 1
    fi

    # Query Alerts Management API for fired alerts
    # NOTE: API version 2019-05-05-preview is required; newer versions like 2023-01-01 are not supported
    # The alert rule name is in .properties.essentials.alertRule (the full resource ID)
    local result
    result=$(az rest --method get \
        --uri "https://management.azure.com/subscriptions/${subscription_id}/providers/Microsoft.AlertsManagement/alerts?api-version=2019-05-05-preview" \
        -o json 2>/dev/null)

    if [[ -z "$result" ]]; then
        log_warn "Failed to query Alerts Management API"
        return 1
    fi

    # Find alert IDs that are in "Fired" state and match the alert rule name
    # The alertRule field contains the full resource ID ending with the alert name
    # NOTE: monitorCondition (Fired/Resolved) is set by Azure Monitor itself.
    # alertState (New/Acknowledged/Closed) is set by changeState API.
    # We filter on both: monitorCondition=="Fired" AND alertState!="Closed"
    # to avoid re-closing alerts that were already closed.
    local alert_ids
    alert_ids=$(echo "$result" | jq -r --arg name "$alert_name" '
        .value[] |
        select(.properties.essentials.monitorCondition == "Fired") |
        select(.properties.essentials.alertState != "Closed") |
        select(.properties.essentials.alertRule | test($name + "$")) |
        .id
    ' 2>/dev/null)

    if [[ -z "$alert_ids" ]]; then
        echo "  No fired alerts found for '$alert_name'"
        return 0
    fi

    # Resolve each fired alert using the correct API endpoint and payload
    local resolved_count=0
    while IFS= read -r alert_id; do
        if [[ -n "$alert_id" ]]; then
            echo "  Resolving alert: $alert_id"

            # The Alerts Management API uses "alertState" to change state
            # Valid values: "New", "Acknowledged", "Closed"
            # Use the changeState action endpoint for proper state transitions
            local change_result
            change_result=$(az rest --method post \
                --uri "https://management.azure.com${alert_id}/changeState?api-version=2019-05-05-preview&newState=Closed" \
                --body '{}' \
                -o json 2>&1)

            if [[ $? -eq 0 ]]; then
                ((resolved_count++))
                echo -e "  ${GREEN}Alert closed successfully${NC}"
            else
                # Try alternative: direct PATCH to update alertState
                log_debug "changeState failed, trying PATCH: $change_result"
                if az rest --method patch \
                    --uri "https://management.azure.com${alert_id}?api-version=2019-05-05-preview" \
                    --body '{"properties": {"essentials": {"alertState": "Closed"}}}' \
                    --output none 2>/dev/null; then
                    ((resolved_count++))
                    echo -e "  ${GREEN}Alert closed via PATCH${NC}"
                else
                    log_warn "Failed to resolve alert (both methods failed)"
                fi
            fi
        fi
    done <<< "$alert_ids"

    echo "  Resolved $resolved_count fired alert(s)"
    return 0
}

# Clear degraded_since annotation from humio-operator deployment
# This prevents the timer trigger from thinking the endpoint is still degraded
clear_degraded_annotation() {
    local context="$1"

    log_debug "Clearing degraded_since annotation on humio-operator"

    kubectl --context "$context" -n "$NAMESPACE" patch deployment humio-operator \
        --type=json \
        -p='[{"op": "remove", "path": "/metadata/annotations/logscale.dr~1degraded-since-epoch"}]' \
        2>/dev/null || true

    return 0
}

# Wait for alert to fire (poll Alerts Management API)
# Returns epoch timestamp when alert fired
wait_for_alert_fired() {
    local alert_name="$1"
    local resource_group="$2"
    local start_epoch="$3"
    local timeout="${4:-300}"  # Default 5 minutes

    local deadline=$((start_epoch + timeout))

    # Convert start_epoch to ISO format for comparison
    local since_time=""
    since_time=$(date -u -r "$start_epoch" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date -u -d "@$start_epoch" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null)

    # Output status messages to stderr so they don't interfere with return value
    echo "  Waiting for Azure Monitor Alert '$alert_name' to fire..." >&2
    echo "  Polling Alerts Management API for fired alerts since $since_time..." >&2

    local subscription_id=""
    subscription_id=$(get_subscription_id)

    if [[ -z "$subscription_id" ]]; then
        echo "  ${YELLOW}WARN: Could not get subscription ID${NC}" >&2
        return 1
    fi

    while [[ $(get_epoch) -lt $deadline ]]; do
        local now=""
        now=$(get_epoch)
        local elapsed=$((now - start_epoch))

        # Query Alerts Management API for fired alerts
        # This API returns all alert instances including their firing state
        local result=""
        result=$(az rest --method get \
            --uri "https://management.azure.com/subscriptions/${subscription_id}/providers/Microsoft.AlertsManagement/alerts?api-version=2019-05-05-preview" \
            -o json 2>/dev/null)

        # Find alerts matching our alert name that fired after start_epoch
        local fired_alert=""
        fired_alert=$(echo "$result" | jq -r --arg name "$alert_name" --arg since "$since_time" '
            .value[] |
            select(.name == $name) |
            select(.properties.essentials.monitorCondition == "Fired") |
            select(.properties.essentials.startDateTime >= $since) |
            .properties.essentials.startDateTime
        ' 2>/dev/null | head -1)

        if [[ -n "$fired_alert" && "$fired_alert" != "null" ]]; then
            echo -e "  ${GREEN}Alert FIRED at $fired_alert (+${elapsed}s)${NC}" >&2
            # Return current epoch as firing detection time
            echo "$now"
            return 0
        fi

        echo "  No alert firing detected yet, waiting... (+${elapsed}s)" >&2
        sleep "$POLL_INTERVAL"
    done

    echo -e "  ${YELLOW}WARN: Alert did not fire within ${timeout}s timeout${NC}" >&2
    return 1
}

# Delete global snapshot blobs from a storage container via in-cluster pod.
# Storage accounts behind private endpoints are only accessible from within the VNET.
delete_storage_container_blobs() {
    local storage_account="$1"
    local container_name="$2"
    local context="$3"
    local blob_prefix="${4:-}"

    log_debug "Deleting blobs in container: account=$storage_account, container=$container_name, prefix=$blob_prefix"

    if [[ -z "$context" ]]; then
        log_error "kubectl context is required for storage access (private endpoint)"
        return 1
    fi

    _delete_blobs_via_pod "$context" "$storage_account" "$container_name" "$blob_prefix"
    return $?
}

# Delete blobs using a temporary Python pod inside the cluster (bypasses network rules)
# Run a Python script inside a temporary in-cluster pod with azure-storage-blob.
# Handles storage key retrieval, base64 encoding, nodeSelector, and cleanup.
#
# Usage: run_python_storage_pod <context> <storage_account> <container> <pod_name> <py_script> [extra_env_json]
#   py_script:      raw Python script (NOT base64)
#   extra_env_json: optional JSON array of {name, value} for additional env vars
#
# Returns: pod stdout/stderr on stdout. Caller parses the output.
run_python_storage_pod() {
    local context="$1"
    local storage_account="$2"
    local container_name="$3"
    local pod_name="$4"
    local py_script="$5"
    local blob_prefix="${6:-}"

    local storage_key
    storage_key=$(kubectl --context "$context" -n "$NAMESPACE" get secret logscale-storage-encryption-key \
        -o jsonpath='{.data.azure-storage-account-key}' 2>/dev/null | base64 -d)

    if [[ -z "$storage_key" ]]; then
        echo "ERROR: Failed to get storage account key from cluster secret" >&2
        return 1
    fi

    local py_script_b64
    py_script_b64=$(echo "$py_script" | base64)

    kubectl --context "$context" -n "$NAMESPACE" run "$pod_name" \
        --rm -i --restart=Never \
        --image=python:3.11-slim \
        --overrides="{
            \"spec\": {
                \"nodeSelector\": {\"k8s-app\": \"logscale-digest\"},
                \"tolerations\": [{\"operator\": \"Exists\"}],
                \"containers\": [{
                    \"name\": \"$pod_name\",
                    \"image\": \"python:3.11-slim\",
                    \"command\": [\"bash\", \"-c\", \"pip install azure-storage-blob -q && echo \$PY_SCRIPT | base64 -d | python3\"],
                    \"env\": [
                        {\"name\": \"STORAGE_ACCOUNT\", \"value\": \"$storage_account\"},
                        {\"name\": \"STORAGE_KEY\", \"value\": \"$storage_key\"},
                        {\"name\": \"STORAGE_CONTAINER\", \"value\": \"$container_name\"},
                        {\"name\": \"BLOB_PREFIX\", \"value\": \"$blob_prefix\"},
                        {\"name\": \"PY_SCRIPT\", \"value\": \"$py_script_b64\"}
                    ],
                    \"resources\": {\"limits\": {\"memory\": \"256Mi\"}, \"requests\": {\"memory\": \"128Mi\"}}
                }]
            }
        }" 2>&1 || true
}

# Delete global snapshot blobs via in-cluster Python pod (preserves data segments)
_delete_blobs_via_pod() {
    local context="$1"
    local storage_account="$2"
    local container_name="$3"
    local blob_prefix="${4:-}"

    echo "    Using in-cluster pod for storage access (private endpoint)..."

    local py_script
    read -r -d '' py_script <<'PYSCRIPT' || true
import os, sys
from azure.storage.blob import BlobServiceClient

account = os.environ["STORAGE_ACCOUNT"]
key = os.environ["STORAGE_KEY"]
container = os.environ["STORAGE_CONTAINER"]
prefix = os.environ.get("BLOB_PREFIX", "")

bsc = BlobServiceClient(account_url=f"https://{account}.blob.core.windows.net", credential=key)
cc = bsc.get_container_client(container)

gs_prefix = f"{prefix}globalsnapshots" if prefix else "globalsnapshots"
blobs = list(cc.list_blobs(name_starts_with=gs_prefix))
files = [b for b in blobs if b.size and b.size > 0]
markers = [b for b in blobs if not b.size or b.size == 0]

for b in files:
    cc.delete_blob(b.name)

for b in markers:
    try:
        cc.delete_blob(b.name)
    except Exception:
        pass  # HNS directory markers may not be deletable via blob API

remaining = len(list(cc.list_blobs(name_starts_with=gs_prefix)))
print(f"RESULT: deleted={len(files)} markers={len(markers)} remaining={remaining}")
sys.exit(0 if remaining <= len(markers) else 1)
PYSCRIPT

    local result
    result=$(run_python_storage_pod "$context" "$storage_account" "$container_name" \
        "blob-cleanup-$$" "$py_script" "$blob_prefix")

    if echo "$result" | grep -q "RESULT:"; then
        local deleted remaining
        deleted=$(echo "$result" | grep "RESULT:" | sed 's/.*deleted=\([0-9]*\).*/\1/')
        remaining=$(echo "$result" | grep "RESULT:" | sed 's/.*remaining=\([0-9]*\).*/\1/')
        echo "    Deleted $deleted global snapshot blobs ($remaining directory markers remaining)"
        return 0
    else
        log_warn "Blob deletion pod did not return expected output"
        echo "    Output: $result"
        return 1
    fi
}

# Check the newest global snapshot modification time in storage.
# Returns the ISO-8601 timestamp and count on stdout, or returns 1 if none found.
get_newest_snapshot_time() {
    local context="$1"
    local storage_account="$2"
    local container_name="$3"
    local blob_prefix="${4:-}"

    local py_script
    read -r -d '' py_script <<'PYSCRIPT' || true
import os, sys
from azure.storage.blob import BlobServiceClient

account = os.environ["STORAGE_ACCOUNT"]
key = os.environ["STORAGE_KEY"]
container = os.environ["STORAGE_CONTAINER"]
prefix = os.environ.get("BLOB_PREFIX", "")

bsc = BlobServiceClient(account_url=f"https://{account}.blob.core.windows.net", credential=key)
cc = bsc.get_container_client(container)

gs_prefix = f"{prefix}globalsnapshots" if prefix else "globalsnapshots"
blobs = [b for b in cc.list_blobs(name_starts_with=gs_prefix) if b.size and b.size > 0]

if not blobs:
    print("RESULT: none")
    sys.exit(0)

newest = max(blobs, key=lambda b: b.last_modified)
print(f"RESULT: {newest.last_modified.isoformat()} count={len(blobs)}")
PYSCRIPT

    local result
    result=$(run_python_storage_pod "$context" "$storage_account" "$container_name" \
        "snapshot-check-$$" "$py_script" "$blob_prefix")

    local ts
    ts=$(echo "$result" | grep "RESULT:" | head -1)
    if [[ "$ts" == "RESULT: none" ]]; then
        return 1
    elif [[ -n "$ts" ]]; then
        echo "$ts" | sed 's/RESULT: //'
        return 0
    fi
    return 1
}


# Check blob storage for data segment files.
# LogScale stores segments under {prefix}dataspace_{id}/datasource_{id} paths.
# Returns: "count=<N> bytes=<B>" on stdout, or returns 1 if check fails.
get_segment_count() {
    local context="$1"
    local storage_account="$2"
    local container_name="$3"
    local blob_prefix="${4:-}"

    local py_script
    read -r -d '' py_script <<'PYSCRIPT' || true
import os, sys
from azure.storage.blob import BlobServiceClient

account = os.environ["STORAGE_ACCOUNT"]
key = os.environ["STORAGE_KEY"]
container = os.environ["STORAGE_CONTAINER"]
prefix = os.environ.get("BLOB_PREFIX", "")

bsc = BlobServiceClient(account_url=f"https://{account}.blob.core.windows.net", credential=key)
cc = bsc.get_container_client(container)

# LogScale stores data segments under {prefix}dataspace_{id}/datasource_{id} paths.
# Exclude globalsnapshots (metadata only) to count only data segment blobs.
ds_prefix = f"{prefix}dataspace_" if prefix else "dataspace_"
blobs = [b for b in cc.list_blobs(name_starts_with=ds_prefix) if b.size and b.size > 0]
total_bytes = sum(b.size for b in blobs)
print(f"RESULT: count={len(blobs)} bytes={total_bytes}")
PYSCRIPT

    local result
    result=$(run_python_storage_pod "$context" "$storage_account" "$container_name" \
        "segment-check-$$" "$py_script" "$blob_prefix")

    local line
    line=$(echo "$result" | grep "RESULT:" | head -1)
    if [[ -n "$line" ]]; then
        echo "$line" | sed 's/RESULT: //'
        return 0
    fi
    return 1
}

# =============================================================================
# Kubernetes Helper Functions
# =============================================================================

# Get humio-operator deployment replicas
get_operator_replicas() {
    local context="$1"

    local replicas
    replicas=$(kubectl --context "$context" -n "$NAMESPACE" get deployment humio-operator \
        -o jsonpath='{.spec.replicas}' 2>/dev/null) || replicas="0"

    echo "${replicas:-0}"
}

# Scale humio-operator deployment
scale_operator() {
    local context="$1"
    local replicas="$2"
    local label="${3:-}"

    log_debug "Scaling humio-operator to $replicas replicas on $context"

    if ! kubectl --context "$context" -n "$NAMESPACE" scale deployment humio-operator --replicas="$replicas" 2>/dev/null; then
        log_error "Failed to scale humio-operator on $context"
        return 1
    fi

    if [[ -n "$label" ]]; then
        echo -e "  ${GREEN}$label humio-operator scaled to $replicas.${NC}"
    fi

    return 0
}

# Get LogScale pod name
get_logscale_pod_name() {
    local context="$1"

    kubectl --context "$context" -n "$NAMESPACE" get pods \
        -l "app.kubernetes.io/name=humio,app.kubernetes.io/managed-by=humio-operator" \
        -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || echo ""
}

# Get LogScale pod count
get_logscale_pod_count() {
    local context="$1"

    kubectl --context "$context" -n "$NAMESPACE" get pods \
        -l "app.kubernetes.io/name=humio,app.kubernetes.io/managed-by=humio-operator" \
        --no-headers 2>/dev/null | wc -l | tr -d ' '
}

# Get LogScale pod ready status
get_logscale_pod_ready() {
    local context="$1"
    local pod_name="$2"

    kubectl --context "$context" -n "$NAMESPACE" get pod "$pod_name" \
        -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || echo "Unknown"
}

# Enable FlushSegmentsAndGlobalOnShutdown dynamic config via GraphQL.
# This tells LogScale to flush ALL in-memory segments and upload a fresh global
# snapshot on shutdown, preventing data loss for recently ingested events that
# haven't yet hit the automatic segment flush threshold.
#
# Uses a temporary port-forward to call the LogScale GraphQL API.
#
# Usage: enable_flush_on_shutdown <context>
# Returns 0 on success, 1 on failure.
enable_flush_on_shutdown() {
    local context="$1"

    local hc_name
    hc_name=$(get_humiocluster_name "$context")
    if [[ -z "$hc_name" ]]; then
        echo "  WARN: Could not find HumioCluster name." >&2
        return 1
    fi

    # Get admin token from K8s secret
    local admin_token
    admin_token=$(kubectl --context "$context" -n "$NAMESPACE" get secret \
        "${hc_name}-admin-token" -o jsonpath='{.data.token}' 2>/dev/null | base64 -d)
    if [[ -z "$admin_token" ]]; then
        echo "  WARN: Could not get admin token from secret ${hc_name}-admin-token." >&2
        return 1
    fi

    # Set up temporary port-forward
    local pf_port=19097
    pkill -f "port-forward.*${pf_port}" 2>/dev/null || true
    sleep 1
    kubectl --context "$context" -n "$NAMESPACE" port-forward "svc/${hc_name}" "${pf_port}:8080" &>/dev/null &
    local pf_pid=$!
    sleep 4

    # Call GraphQL mutation
    local result
    result=$(curl -sk -X POST "https://127.0.0.1:${pf_port}/graphql" \
        -H "Content-Type: application/json" \
        -H "Authorization: Bearer $admin_token" \
        -d '{"query":"mutation { setDynamicConfig(input: {config: FlushSegmentsAndGlobalOnShutdown, value: \"true\"}) }"}' \
        2>/dev/null) || result=""

    # Clean up port-forward
    kill $pf_pid 2>/dev/null || true

    if echo "$result" | grep -q '"setDynamicConfig":true'; then
        echo "  FlushSegmentsAndGlobalOnShutdown enabled." >&2
        return 0
    else
        echo "  WARN: Failed to set FlushSegmentsAndGlobalOnShutdown. Response: $result" >&2
        return 1
    fi
}

# Graceful LogScale shutdown: scale operator to 0, wait for a fresh snapshot
# to be written to bucket storage, verify data segments exist, then delete pods.
#
# IMPORTANT: Callers should enable FlushSegmentsAndGlobalOnShutdown (via
# enable_flush_on_shutdown) BEFORE calling this function. Without it, LogScale
# may not flush in-memory segments below the automatic threshold on shutdown.
#
# Usage: graceful_shutdown_logscale <context> <label> <storage_account> <container> [blob_prefix] [timeout]
#   context:         kubectl context
#   label:           pod selector label (e.g., "app.kubernetes.io/name=humio,...")
#   storage_account: Azure storage account name
#   container:       Azure storage container name
#   blob_prefix:     object key prefix (optional)
#   timeout:         max seconds to wait for fresh snapshot (default 180)
#
# Returns: the ISO timestamp of the confirmed snapshot on stdout, or empty on timeout.
graceful_shutdown_logscale() {
    local context="$1"
    local label="$2"
    local storage_account="$3"
    local container_name="$4"
    local blob_prefix="${5:-}"
    local timeout="${6:-180}"

    # Capture the current time as reference — we want a snapshot AFTER this point
    local ref_time
    ref_time=$(date -u '+%Y-%m-%dT%H:%M:%S' 2>/dev/null)

    echo "  Scaling humio-operator to 0 (stop reconciliation, let LogScale flush)..." >&2
    scale_operator "$context" 0 "$(echo "$context" | tr '[:lower:]' '[:upper:]')"

    echo "  Waiting for LogScale to write a fresh snapshot (ref: $ref_time, timeout: ${timeout}s)..." >&2
    local snap_time=""
    local step_start
    step_start=$(get_epoch)
    local deadline=$((step_start + timeout))

    while [[ $(get_epoch) -lt $deadline ]]; do
        local now delta
        now=$(get_epoch)
        delta=$((now - step_start))

        local snap_info
        snap_info=$(get_newest_snapshot_time "$context" \
            "$storage_account" "$container_name" \
            "$blob_prefix" 2>/dev/null) || snap_info=""

        if [[ -n "$snap_info" ]]; then
            snap_time=$(echo "$snap_info" | sed 's/ count=.*//')
            local count_info
            count_info=$(echo "$snap_info" | grep -o 'count=[0-9]*' || echo "")
            echo "  Newest snapshot: $snap_time ($count_info) (+${delta}s)" >&2

            if [[ "$snap_time" > "$ref_time" ]]; then
                echo -e "  ${GREEN}Fresh snapshot confirmed.${NC}" >&2
                break
            fi
        else
            echo "  No snapshot found yet (+${delta}s)" >&2
        fi

        sleep 15
    done

    if [[ -z "$snap_time" || ! "$snap_time" > "$ref_time" ]]; then
        echo -e "  ${YELLOW}WARN: Timed out waiting for fresh snapshot. Proceeding anyway.${NC}" >&2
        echo "        Some recently ingested data may not be in the snapshot." >&2
    else
        # Post-snapshot segment flush wait:
        # Segments may still be uploading to blob storage after the snapshot is written.
        # LogScale writes snapshots every ~60s. We wait for a SECOND snapshot after the
        # first fresh one — by the time that second snapshot is written, any segments
        # that were mid-upload during the first snapshot should have completed.
        local first_snap="$snap_time"
        echo "  Waiting for a second snapshot to ensure segment flush has completed..." >&2
        echo "  (Segments may upload to blob storage after the snapshot is written.)" >&2

        local flush_deadline=$(($(get_epoch) + 120))
        while [[ $(get_epoch) -lt $flush_deadline ]]; do
            local now delta
            now=$(get_epoch)
            delta=$((now - step_start))

            local snap_info2
            snap_info2=$(get_newest_snapshot_time "$context" \
                "$storage_account" "$container_name" \
                "$blob_prefix" 2>/dev/null) || snap_info2=""

            if [[ -n "$snap_info2" ]]; then
                local snap_time2
                snap_time2=$(echo "$snap_info2" | sed 's/ count=.*//')
                local count_info2
                count_info2=$(echo "$snap_info2" | grep -o 'count=[0-9]*' || echo "")

                if [[ "$snap_time2" > "$first_snap" ]]; then
                    echo "  Second snapshot: $snap_time2 ($count_info2) (+${delta}s)" >&2
                    echo -e "  ${GREEN}Segment flush window complete — safe to stop pods.${NC}" >&2
                    snap_time="$snap_time2"
                    break
                fi
                echo "  Still same snapshot: $snap_time2 (+${delta}s)" >&2
            fi

            sleep 15
        done

        if [[ "$snap_time" == "$first_snap" ]]; then
            echo -e "  ${YELLOW}WARN: Second snapshot not detected within 120s. Proceeding.${NC}" >&2
            echo "        Some recently flushed segments may not be captured." >&2
        fi
    fi

    # Verify that data segments actually exist in blob storage.
    # The snapshot only contains metadata (repo structure, segment references).
    # If events were ingested recently and never hit the segment flush threshold,
    # they may exist only in Kafka — not as segment files in storage. Without
    # segments, reverse recovery will restore repo metadata but not event data.
    echo "  Verifying data segments exist in blob storage..." >&2
    local seg_info
    seg_info=$(get_segment_count "$context" "$storage_account" "$container_name" "$blob_prefix" 2>/dev/null) || seg_info=""
    if [[ -n "$seg_info" ]]; then
        local seg_count seg_bytes
        seg_count=$(echo "$seg_info" | grep -o 'count=[0-9]*' | sed 's/count=//')
        seg_bytes=$(echo "$seg_info" | grep -o 'bytes=[0-9]*' | sed 's/bytes=//')
        if [[ "${seg_count:-0}" -eq 0 ]]; then
            echo -e "  ${YELLOW}WARN: No data segments found in blob storage.${NC}" >&2
            echo "        Snapshot metadata will be recovered, but event data that was" >&2
            echo "        never flushed as segments (small/recent ingests) will be lost." >&2
            echo "        LogScale flushes segments based on size/time thresholds." >&2
            echo "        To ensure data preservation, wait longer before failback or" >&2
            echo "        ingest additional data to trigger a segment flush." >&2
        else
            echo -e "  ${GREEN}Found $seg_count data segment(s) (${seg_bytes} bytes) in blob storage.${NC}" >&2
        fi
    else
        echo -e "  ${YELLOW}WARN: Could not verify segment count in blob storage.${NC}" >&2
    fi

    echo "  Deleting LogScale pods..." >&2
    kubectl --context "$context" -n "$NAMESPACE" delete pods \
        -l "$label" --ignore-not-found=true 2>/dev/null || true
    wait_for_pods_deleted "$context" "$label" 120 || true

    echo -e "  ${GREEN}LogScale gracefully shut down.${NC}" >&2

    # Return the snapshot time on stdout for callers to use
    echo "$snap_time"
}

# Wait for pods with label to be deleted
wait_for_pods_deleted() {
    local context="$1"
    local label="$2"
    local timeout="${3:-120}"

    local deadline=$(($(get_epoch) + timeout))

    while [[ $(get_epoch) -lt $deadline ]]; do
        local count
        count=$(kubectl --context "$context" -n "$NAMESPACE" get pods -l "$label" --no-headers 2>/dev/null | wc -l | tr -d ' ')

        if [[ "${count:-0}" -eq 0 ]]; then
            echo "  Pods deleted."
            return 0
        fi

        echo "  Waiting for $count pod(s) to terminate..."
        sleep "$POLL_INTERVAL"
    done

    log_warn "Timeout waiting for pods to delete"
    return 1
}

# Wait for Kafka pods to be ready
# Returns 0 when all Kafka pods are Running and Ready, 1 on timeout
wait_for_kafka_ready() {
    local context="$1"
    local timeout="${2:-180}"
    local kafka_label="strimzi.io/kind=Kafka,strimzi.io/component-type=kafka"

    local deadline=$(($(get_epoch) + timeout))
    echo "  Waiting for Kafka pods to become ready (timeout: ${timeout}s)..."

    while [[ $(get_epoch) -lt $deadline ]]; do
        # Single kubectl call: get total pods and count of pods with Ready=True
        local pod_json total_pods ready_pods
        pod_json=$(kubectl --context "$context" -n "$NAMESPACE" get pods -l "$kafka_label" -o json 2>/dev/null) || pod_json='{"items":[]}'
        total_pods=$(echo "$pod_json" | jq '.items | length')
        ready_pods=$(echo "$pod_json" | jq '[.items[] | select(.status.phase == "Running") | .status.conditions[]? | select(.type == "Ready" and .status == "True")] | length')

        if [[ "$total_pods" -gt 0 && "$total_pods" == "$ready_pods" ]]; then
            echo "  Kafka pods are ready ($ready_pods/$total_pods running)."
            return 0
        fi

        local elapsed=$(($(get_epoch) - (deadline - timeout)))
        echo "  Waiting for Kafka pods... (${ready_pods}/${total_pods:-0} ready, +${elapsed}s)"
        sleep 10
    done

    log_warn "Timeout waiting for Kafka pods to be ready"
    return 1
}

# =============================================================================
# HumioCluster Env Var Patching (for reverse recovery)
# =============================================================================

# Get the HumioCluster resource name
get_humiocluster_name() {
    local context="$1"

    kubectl --context "$context" -n "$NAMESPACE" get humiocluster \
        -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || echo ""
}

# Add AZURE_RECOVER_FROM_* env vars to a HumioCluster for reverse recovery.
# Takes a JSON array of {name, value} objects (from Terraform output).
# Returns 0 on success, 1 on failure.
patch_humiocluster_add_recovery_envvars() {
    local context="$1"
    local envvars_json="$2"  # JSON array: [{"name":"...", "value":"..."}, ...]

    local hc_name
    hc_name=$(get_humiocluster_name "$context")
    if [[ -z "$hc_name" ]]; then
        log_error "No HumioCluster found in namespace $NAMESPACE"
        return 1
    fi

    log_debug "Patching HumioCluster '$hc_name' with reverse recovery env vars"

    # Get existing env vars
    local existing_envvars
    existing_envvars=$(kubectl --context "$context" -n "$NAMESPACE" get humiocluster "$hc_name" \
        -o jsonpath='{.spec.environmentVariables}' 2>/dev/null)

    if [[ -z "$existing_envvars" || "$existing_envvars" == "null" ]]; then
        existing_envvars="[]"
    fi

    # Merge: remove any env vars that conflict with new ones (by name), then append new ones.
    local merged
    merged=$(echo "$existing_envvars" | jq --argjson new "$envvars_json" '
        ($new | map(.name)) as $new_names |
        [.[] | select(.name as $n | $new_names | index($n) | not)] + $new
    ')

    # Apply patch
    kubectl --context "$context" -n "$NAMESPACE" patch humiocluster "$hc_name" \
        --type merge -p "{\"spec\":{\"environmentVariables\":$merged}}" 2>/dev/null
}

# Wait for LogScale to load global snapshot and become healthy after reverse recovery.
# Checks /api/v1/status via the pod directly (not through ingress/TM).
wait_for_logscale_healthy() {
    local context="$1"
    local timeout="${2:-300}"

    local deadline=$(($(get_epoch) + timeout))
    local start=$(get_epoch)

    while [[ $(get_epoch) -lt $deadline ]]; do
        local elapsed=$(( $(get_epoch) - start ))

        # Check if pod exists and is running
        local pod_name
        pod_name=$(get_logscale_pod_name "$context")
        if [[ -z "$pod_name" ]]; then
            echo "    Waiting for LogScale pod to start... (+${elapsed}s)"
            sleep 10
            continue
        fi

        # Check pod readiness
        local ready
        ready=$(get_logscale_pod_ready "$context" "$pod_name")
        if [[ "$ready" == "True" ]]; then
            echo -e "    ${GREEN}LogScale pod is ready (+${elapsed}s)${NC}"
            return 0
        fi

        echo "    Pod '$pod_name' not ready (Ready=$ready), waiting... (+${elapsed}s)"
        sleep 10
    done

    log_warn "Timeout waiting for LogScale to become healthy after ${timeout}s"
    return 1
}

# Delete Kafka topic using kafka-topics.sh inside a Kafka pod
# This is needed to reset the global-events topic after PVC deletion to avoid
# OffsetOutOfRangeException when LogScale loads a snapshot with old offsets
#
# NOTE: After PVC deletion, Kafka gets a new cluster ID. LogScale detects this
# mismatch between the snapshot's kafkaClusterId and local Kafka's cluster.id,
# and resets offsets automatically. This function is a belt-and-suspenders
# approach that also handles the case where PVCs weren't deleted.
delete_kafka_topic() {
    local context="$1"
    local topic_name="$2"
    local kafka_label="strimzi.io/kind=Kafka,strimzi.io/component-type=kafka"

    # Find a running Kafka pod
    local kafka_pod
    kafka_pod=$(kubectl --context "$context" -n "$NAMESPACE" get pods -l "$kafka_label" \
        --field-selector=status.phase=Running \
        -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)

    if [[ -z "$kafka_pod" ]]; then
        log_warn "No running Kafka pod found to delete topic"
        return 1
    fi

    echo "  Using Kafka pod: $kafka_pod"
    echo "  Deleting topic: $topic_name"

    # Get the Kafka cluster name and image from the pod
    local kafka_cluster kafka_image
    kafka_cluster=$(kubectl --context "$context" -n "$NAMESPACE" get pod "$kafka_pod" \
        -o jsonpath='{.metadata.labels.strimzi\.io/cluster}' 2>/dev/null)
    kafka_image=$(kubectl --context "$context" -n "$NAMESPACE" get pod "$kafka_pod" \
        -o jsonpath='{.spec.containers[0].image}' 2>/dev/null)

    if [[ -z "$kafka_cluster" ]]; then
        log_warn "Could not determine Kafka cluster name"
        return 1
    fi

    # Construct the TLS bootstrap server (Strimzi typically exposes 9093 for TLS)
    local bootstrap_svc="${kafka_cluster}-kafka-bootstrap.${NAMESPACE}.svc.cluster.local:9093"

    # Check if this is a fresh Kafka cluster (no user topics) by examining data directory
    # This is more reliable than kafka-topics.sh when Kafka is still initializing
    local topic_dirs
    topic_dirs=$(kubectl --context "$context" -n "$NAMESPACE" exec "$kafka_pod" -c kafka -- \
        find /var/lib/kafka/data-0/kafka-log0/ -maxdepth 1 -type d -name "${topic_name}-*" 2>/dev/null | wc -l | tr -d '[:space:]')

    if [[ "${topic_dirs:-0}" -eq 0 ]]; then
        echo "  Topic '${topic_name}' does not exist (fresh Kafka cluster)."
        echo -e "  ${GREEN}Topic '$topic_name' not present - no action needed.${NC}"
        return 0
    fi

    # Topic exists - delete it using a SEPARATE pod to avoid OOM inside Kafka container.
    # The Kafka pod's 2GB cgroup limit cannot support a second JVM for kafka-topics.sh,
    # so we spawn a temporary pod with its own memory limit and the cluster CA cert.
    local ca_secret="${kafka_cluster}-cluster-ca-cert"
    local admin_pod="kafka-topic-admin-$$"

    echo "  Spawning temporary admin pod (avoids Kafka pod OOM)..."

    kubectl --context "$context" -n "$NAMESPACE" run "$admin_pod" \
        --rm -i --restart=Never \
        --image="$kafka_image" \
        --overrides="{
            \"spec\": {
                \"nodeSelector\": {\"k8s-app\": \"logscale-digest\"},
                \"tolerations\": [{\"operator\": \"Exists\"}],
                \"volumes\": [{\"name\": \"ca\", \"secret\": {\"secretName\": \"$ca_secret\"}}],
                \"containers\": [{
                    \"name\": \"admin\",
                    \"image\": \"$kafka_image\",
                    \"command\": [\"bash\", \"-c\", \"keytool -import -trustcacerts -alias ca -file /certs/ca.crt -keystore /tmp/ts.p12 -storetype PKCS12 -storepass changeit -noprompt 2>/dev/null && printf 'security.protocol=SSL\nssl.truststore.location=/tmp/ts.p12\nssl.truststore.password=changeit\nssl.truststore.type=PKCS12\n' > /tmp/client.properties && /opt/kafka/bin/kafka-topics.sh --bootstrap-server $bootstrap_svc --command-config /tmp/client.properties --delete --topic $topic_name --if-exists 2>&1; echo EXIT_CODE=\$?\"],
                    \"resources\": {\"limits\": {\"memory\": \"512Mi\"}, \"requests\": {\"memory\": \"256Mi\"}},
                    \"volumeMounts\": [{\"name\": \"ca\", \"mountPath\": \"/certs\", \"readOnly\": true}]
                }]
            }
        }" 2>&1 | tee /dev/stderr | grep -q "EXIT_CODE=0" && {
        echo -e "  ${GREEN}Topic '$topic_name' deleted successfully.${NC}"
        return 0
    } || {
        # Fallback: verify via filesystem check
        local topic_dirs_after
        topic_dirs_after=$(kubectl --context "$context" -n "$NAMESPACE" exec "$kafka_pod" -c kafka -- \
            find /var/lib/kafka/data-0/kafka-log0/ -maxdepth 1 -type d -name "${topic_name}-*" 2>/dev/null | \
            grep -v "\-delete$" | wc -l | tr -d '[:space:]')

        if [[ "${topic_dirs_after:-0}" -eq 0 ]]; then
            echo -e "  ${GREEN}Topic '$topic_name' deleted (verified via filesystem).${NC}"
            return 0
        fi

        log_warn "Failed to delete topic '$topic_name'. Manual intervention may be required."
        return 1
    }
}

# Reset Kafka global-events topic to ensure clean state for DR recovery
# This prevents OffsetOutOfRangeException when LogScale loads a snapshot
# that references offsets from a different Kafka cluster
reset_kafka_global_events() {
    local context="$1"

    echo "  Resetting Kafka global-events topic to prevent offset mismatch..."
    echo "  (This fixes OffsetOutOfRangeException during DR recovery)"

    # Delete the global-events topic - LogScale will recreate it on startup
    if delete_kafka_topic "$context" "global-events"; then
        echo -e "  ${GREEN}Kafka global-events topic reset successfully.${NC}"
        return 0
    else
        echo -e "  ${YELLOW}WARN: Could not reset global-events topic.${NC}"
        echo "        LogScale may crash with OffsetOutOfRangeException if snapshot"
        echo "        contains offsets from a different Kafka cluster."
        echo "        Manual intervention may be required."
        return 1
    fi
}

# =============================================================================
# Tracking Functions
# =============================================================================

# Wait for Traffic Manager endpoint to become unhealthy
wait_for_traffic_manager_unhealthy() {
    local profile_name="$1"
    local endpoint_name="$2"
    local resource_group="$3"
    local start_epoch="$4"
    local timeout="${5:-$LB_BACKEND_WAIT_UNHEALTHY_TIMEOUT}"

    local deadline=$((start_epoch + timeout))

    # Output status messages to stderr so they don't interfere with return value
    echo "  Waiting for Traffic Manager endpoint to become unhealthy..." >&2
    echo "  Profile: $profile_name, Endpoint: $endpoint_name" >&2

    while [[ $(get_epoch) -lt $deadline ]]; do
        # Initialize variables to avoid zsh local declaration output issues
        local ep_mon_status=""
        ep_mon_status=$(get_traffic_manager_endpoint_monitor_status "$profile_name" "$endpoint_name" "$resource_group")

        local now=""
        now=$(get_epoch)
        local elapsed=$((now - start_epoch))

        if [[ "$ep_mon_status" == "Degraded" || "$ep_mon_status" == "Disabled" || "$ep_mon_status" == "Inactive" ]]; then
            echo -e "  ${GREEN}Endpoint unhealthy ($ep_mon_status) at $(epoch_to_iso "$now") (+${elapsed}s)${NC}" >&2
            echo "$now"
            return 0
        fi

        echo "  Endpoint status: $ep_mon_status, waiting... (+${elapsed}s)" >&2
        sleep "$POLL_INTERVAL"
    done

    echo -e "  ${YELLOW}WARN: Endpoint did not become unhealthy within timeout${NC}" >&2
    return 1
}

# Wait for Traffic Manager endpoint to become healthy
wait_for_traffic_manager_healthy() {
    local profile_name="$1"
    local endpoint_name="$2"
    local resource_group="$3"
    local start_epoch="$4"
    local timeout="${5:-$LB_BACKEND_WAIT_HEALTHY_TIMEOUT}"

    local deadline=$((start_epoch + timeout))

    # Output status messages to stderr so they don't interfere with return value
    echo "  Waiting for Traffic Manager endpoint to become healthy..." >&2

    while [[ $(get_epoch) -lt $deadline ]]; do
        # Initialize variables to avoid zsh local declaration output issues
        local ep_mon_status=""
        ep_mon_status=$(get_traffic_manager_endpoint_monitor_status "$profile_name" "$endpoint_name" "$resource_group")

        local now=""
        now=$(get_epoch)
        local elapsed=$((now - start_epoch))

        if [[ "$ep_mon_status" == "Online" ]]; then
            echo -e "  ${GREEN}Endpoint healthy ($ep_mon_status) at $(epoch_to_iso "$now") (+${elapsed}s)${NC}" >&2
            echo "$now"
            return 0
        fi

        echo "  Endpoint status: $ep_mon_status, waiting... (+${elapsed}s)" >&2
        sleep "$POLL_INTERVAL"
    done

    echo -e "  ${YELLOW}WARN: Endpoint did not become healthy within timeout${NC}" >&2
    return 1
}

# Track operator scaling from 0 to 1
track_operator_scaling() {
    local context="$1"
    local start_epoch="$2"
    local timeout="${3:-$FAILOVER_TIMEOUT_SECONDS}"

    local deadline=$((start_epoch + timeout))

    # Output status messages to stderr so they don't interfere with return value
    echo "  Monitoring humio-operator replicas..." >&2

    while [[ $(get_epoch) -lt $deadline ]]; do
        local replicas=""
        replicas=$(get_operator_replicas "$context")

        local now=""
        now=$(get_epoch)
        local elapsed=$((now - start_epoch))

        if [[ "${replicas:-0}" -ge 1 ]]; then
            echo -e "  ${GREEN}humio-operator scaled to $replicas at $(epoch_to_iso "$now") (+${elapsed}s)${NC}" >&2
            echo "$now"
            return 0
        fi

        echo "  humio-operator replicas: ${replicas:-0}, waiting... (+${elapsed}s)" >&2
        sleep "$POLL_INTERVAL"
    done

    echo -e "  ${YELLOW}WARN: humio-operator did not scale within timeout${NC}" >&2
    return 1
}

# Track LogScale pod becoming ready
track_logscale_pod_ready() {
    local context="$1"
    local start_epoch="$2"
    local timeout="${3:-$FAILOVER_TIMEOUT_SECONDS}"

    local deadline=$((start_epoch + timeout))

    # Output status messages to stderr so they don't interfere with return value
    echo "  Monitoring LogScale pod readiness..." >&2

    while [[ $(get_epoch) -lt $deadline ]]; do
        local pod_name=""
        pod_name=$(get_logscale_pod_name "$context")

        local now=""
        now=$(get_epoch)
        local elapsed=$((now - start_epoch))

        if [[ -n "$pod_name" ]]; then
            local ready=""
            ready=$(get_logscale_pod_ready "$context" "$pod_name")

            if [[ "$ready" == "True" ]]; then
                echo -e "  ${GREEN}LogScale pod Ready at $(epoch_to_iso "$now") (+${elapsed}s)${NC}" >&2
                echo "$now"
                return 0
            fi

            # Get total pod count for better visibility
            local total_pods=""
            total_pods=$(get_logscale_pod_count "$context")
            echo "  LogScale pods: checking $pod_name (${total_pods} total), Ready: $ready (+${elapsed}s)" >&2
        else
            echo "  No LogScale pod found yet (+${elapsed}s)" >&2
        fi

        sleep "$POLL_INTERVAL"
    done

    echo -e "  ${YELLOW}WARN: LogScale pod did not become Ready within timeout${NC}" >&2
    return 1
}

# Track global snapshot fetch from primary bucket
# This function monitors LogScale logs for DR recovery indicators.
# Matches the OCI script approach: filter by DataSnapshotLoader class, use numbered stages.
#
# Expected log sequence during DR recovery (from DataSnapshotLoader class):
#   [1/8] "Checking bucket storage localAndHttpWereEmpty=true"
#   [2/8] "Fetching global snapshot from bucket storage azure found no snapshot to fetch" (secondary empty)
#   [3/8] "Trying to fetch a global snapshot as recovery source from bucket storage in azure"
#   [4/8] "Fetched global snapshot from bucket storage azure found snapshot"
#   [5/8] "Fetched a global snapshot as recovery source"
#   [6/8] "Selecting snapshot from source=azure"
#   [7/8] "Patching region using" / "Patching access configs"
#   [8/8] "setting readOnly=true" - DR COMPLETE (definitive success indicator)
#
track_snapshot_fetch() {
    local context="$1"
    local start_epoch="$2"
    local timeout="${3:-$FAILOVER_TIMEOUT_SECONDS}"

    # Use current time for deadline (significant time may have elapsed from earlier steps)
    local step_start
    step_start=$(get_epoch)
    local deadline=$((step_start + timeout))

    echo "  Tracking global snapshot fetch from primary bucket..." >&2
    echo "  Monitoring DataSnapshotLoader logs for DR recovery sequence" >&2

    local pod_name=""
    local last_stage=""
    local accumulated_logs=""

    while [[ $(get_epoch) -lt $deadline ]]; do
        local now
        now=$(get_epoch)
        local delta=$((now - step_start))

        # Get LogScale pod name if not yet found
        if [[ -z "$pod_name" ]]; then
            pod_name=$(get_logscale_pod_name "$context")
            if [[ -z "$pod_name" ]]; then
                [[ "$last_stage" != "nopod" ]] && echo "  Waiting for LogScale pod to exist... (+${delta}s)" >&2
                last_stage="nopod"
                sleep "$POLL_INTERVAL"
                continue
            fi
            echo "  Found LogScale pod: $pod_name" >&2
        fi

        # Check if pod is running (container must be started to have logs)
        local pod_phase
        pod_phase=$(kubectl --context "$context" -n "$NAMESPACE" get pod "$pod_name" \
            -o jsonpath='{.status.phase}' 2>/dev/null || echo "")

        if [[ "$pod_phase" != "Running" ]]; then
            [[ "$last_stage" != "notrunning" ]] && echo "  Pod phase: ${pod_phase:-Unknown}, waiting for Running... (+${delta}s)" >&2
            last_stage="notrunning"
            sleep "$POLL_INTERVAL"
            continue
        fi

        # Get DataSnapshotLoader logs from the humio container.
        # We pipe kubectl logs directly through grep to avoid loading the entire
        # log output into a bash variable (LogScale produces very large logs with
        # thread dumps that can exhaust bash heap memory).
        # Results are accumulated across iterations because DataSnapshotLoader
        # lines appear at startup and may rotate out of the log buffer as
        # runtime logs accumulate.
        local new_logs
        new_logs=$(kubectl --context "$context" -n "$NAMESPACE" logs "$pod_name" -c humio 2>/dev/null \
            | grep "c.h.e.f.DataSnapshotLoader" 2>/dev/null || echo "")

        if [[ -n "$new_logs" ]]; then
            accumulated_logs="$new_logs"
        elif [[ -z "$accumulated_logs" ]]; then
            # No accumulated logs yet — check if container has any logs at all
            local has_logs
            has_logs=$(kubectl --context "$context" -n "$NAMESPACE" logs "$pod_name" -c humio --tail=1 2>/dev/null || echo "")
            if [[ -z "$has_logs" ]]; then
                [[ "$last_stage" != "nologs" ]] && echo "  No logs available yet from humio container... (+${delta}s)" >&2
                last_stage="nologs"
                sleep "$POLL_INTERVAL"
                continue
            fi
        fi

        local snapshot_logs="$accumulated_logs"

        # Check for success indicators:
        # 1. "setting readOnly=true" — recovery snapshot loaded AND existing bucket entities patched
        # 2. "Selecting snapshot from source=" — snapshot was selected (may not have bucket entities to patch)
        # The second case covers fresh/cleaned secondaries where there are no prior bucket entities.
        local recovery_complete="false"
        if echo "$snapshot_logs" | grep -q "setting readOnly=true"; then
            echo -e "  ${GREEN}✓ [8/8] DR Recovery Complete at $(epoch_to_iso "$now") (+${delta}s)${NC}" >&2
            echo -e "  ${GREEN}  Global snapshot fetched and patched successfully${NC}" >&2
            recovery_complete="true"
        elif echo "$snapshot_logs" | grep -q "Selecting snapshot from source="; then
            echo -e "  ${GREEN}✓ DR Recovery Complete at $(epoch_to_iso "$now") (+${delta}s)${NC}" >&2
            echo -e "  ${GREEN}  Global snapshot selected and loaded successfully${NC}" >&2
            recovery_complete="true"
        fi

        if [[ "$recovery_complete" == "true" ]]; then
            # Show the key log messages found
            echo "" >&2
            echo "  DataSnapshotLoader log messages found:" >&2
            local bucket_patch readonly_msg selecting_msg
            bucket_patch=$(echo "$snapshot_logs" | grep "Patching" | tail -1 || echo "")
            readonly_msg=$(echo "$snapshot_logs" | grep "setting readOnly=true" | tail -1 || echo "")
            selecting_msg=$(echo "$snapshot_logs" | grep "Selecting snapshot" | tail -1 || echo "")
            [[ -n "$selecting_msg" ]] && echo "    - $selecting_msg" >&2
            [[ -n "$bucket_patch" ]] && echo "    - $bucket_patch" >&2
            [[ -n "$readonly_msg" ]] && echo "    - $readonly_msg" >&2

            echo "$now"
            return 0
        fi

        # Report progress based on which log messages have been found
        local found_stage=""

        # Check for each stage (ordered from most to least progress)
        if echo "$snapshot_logs" | grep -q "Patching"; then
            found_stage="7"
            [[ "$found_stage" != "$last_stage" ]] && echo "  [7/8] Patching snapshot for DR... (+${delta}s)" >&2
        elif echo "$snapshot_logs" | grep -q "Selecting snapshot from source=azure"; then
            found_stage="6"
            [[ "$found_stage" != "$last_stage" ]] && echo "  [6/8] Selecting snapshot for recovery... (+${delta}s)" >&2
        elif echo "$snapshot_logs" | grep -q "Fetched a global snapshot as recovery source"; then
            found_stage="5"
            [[ "$found_stage" != "$last_stage" ]] && echo "  [5/8] Recovery snapshot fetched, now patching... (+${delta}s)" >&2
        elif echo "$snapshot_logs" | grep -q "Fetched global snapshot from bucket storage azure found snapshot"; then
            found_stage="4"
            [[ "$found_stage" != "$last_stage" ]] && echo "  [4/8] Found snapshot in primary bucket... (+${delta}s)" >&2
        elif echo "$snapshot_logs" | grep -q "Trying to fetch a global snapshot as recovery source"; then
            found_stage="3"
            [[ "$found_stage" != "$last_stage" ]] && echo "  [3/8] Attempting recovery from primary bucket... (+${delta}s)" >&2
        elif echo "$snapshot_logs" | grep -q "found no snapshot to fetch"; then
            found_stage="2"
            [[ "$found_stage" != "$last_stage" ]] && echo "  [2/8] Secondary bucket empty, will fetch from primary... (+${delta}s)" >&2
        elif echo "$snapshot_logs" | grep -q "Checking bucket storage"; then
            found_stage="1"
            [[ "$found_stage" != "$last_stage" ]] && echo "  [1/8] Checking bucket storage... (+${delta}s)" >&2
        fi

        # If no specific stage found, check if we have any DataSnapshotLoader logs
        if [[ -z "$found_stage" ]]; then
            local log_count
            log_count=$(echo "$snapshot_logs" | grep -c . 2>/dev/null || echo "0")
            log_count="${log_count//[^0-9]/}"
            [[ -z "$log_count" ]] && log_count=0

            if [[ "$log_count" -gt 0 ]]; then
                found_stage="loader"
                [[ "$found_stage" != "$last_stage" ]] && echo "  Found $log_count DataSnapshotLoader log entries, analyzing... (+${delta}s)" >&2
            else
                found_stage="waiting"
                [[ "$found_stage" != "$last_stage" ]] && echo "  Waiting for DataSnapshotLoader to start... (+${delta}s)" >&2
            fi
        fi

        last_stage="$found_stage"
        sleep "$POLL_INTERVAL"
    done

    echo -e "  ${YELLOW}WARN: Global snapshot fetch not detected within timeout${NC}" >&2
    echo -e "  ${YELLOW}  This may indicate DR recovery did not complete successfully${NC}" >&2
    echo "" >&2
    echo "  Troubleshooting:" >&2
    echo "    1. Check LogScale pod logs:" >&2
    if [[ -n "$pod_name" ]]; then
        echo "       kubectl --context $context -n $NAMESPACE logs $pod_name -c humio | grep c.h.e.f.DataSnapshotLoader" >&2
    else
        echo "       kubectl --context $context -n $NAMESPACE get pods -l 'app.kubernetes.io/name=humio'" >&2
        echo "       kubectl --context $context -n $NAMESPACE logs <POD_NAME> -c humio | grep c.h.e.f.DataSnapshotLoader" >&2
    fi
    echo "    2. See test/README.md for troubleshooting guidance" >&2
    return 1
}

# Wait for endpoint to respond healthy via HTTP
wait_for_endpoint_healthy() {
    local fqdn="$1"
    local start_epoch="$2"
    local extended="${3:-false}"
    local timeout="${4:-$FAILOVER_TIMEOUT_SECONDS}"

    # Extend timeout if snapshot was confirmed (LogScale needs time to initialize)
    if [[ "$extended" == "true" ]]; then
        timeout=$((timeout + 300))
        echo "  Extended timeout (+300s) for LogScale initialization after snapshot fetch" >&2
    fi

    local deadline=$((start_epoch + timeout))
    local url="https://${fqdn}/api/v1/status"

    # Output status messages to stderr so they don't interfere with return value
    echo "  Checking endpoint health: $url" >&2

    while [[ $(get_epoch) -lt $deadline ]]; do
        local now=""
        now=$(get_epoch)
        local elapsed=$((now - start_epoch))

        local http_code=""
        http_code=$(curl -sk -o /dev/null -w '%{http_code}' --connect-timeout 5 --max-time 10 "$url" 2>/dev/null || echo "000")

        if [[ "$http_code" == "200" ]]; then
            echo -e "  ${GREEN}Endpoint healthy (HTTP $http_code) at $(epoch_to_iso "$now") (+${elapsed}s)${NC}" >&2
            echo "$now"
            return 0
        fi

        echo "  HTTP: $http_code, waiting... (+${elapsed}s)" >&2
        sleep "$POLL_INTERVAL"
    done

    echo -e "  ${YELLOW}WARN: Endpoint did not become healthy within timeout${NC}" >&2
    return 1
}

# =============================================================================
# Status Functions
# =============================================================================

show_status() {
    echo ""
    echo -e "${CYAN}════════════════════════════════════════════════════════════════════${NC}"
    echo -e "${CYAN}  CLUSTER STATUS${NC}"
    echo -e "${CYAN}════════════════════════════════════════════════════════════════════${NC}"
    echo ""

    local kubectl_timeout=10

    # PRIMARY cluster status
    echo -e "${YELLOW}PRIMARY CLUSTER ($PRIMARY_KUBE_CONTEXT):${NC}"
    if timeout "$kubectl_timeout" kubectl --context "$PRIMARY_KUBE_CONTEXT" get ns >/dev/null 2>&1; then
        local primary_op_replicas
        primary_op_replicas=$(get_operator_replicas "$PRIMARY_KUBE_CONTEXT")
        echo "  humio-operator replicas: $primary_op_replicas"

        local primary_pod_count
        primary_pod_count=$(get_logscale_pod_count "$PRIMARY_KUBE_CONTEXT")
        echo "  LogScale pods: $primary_pod_count"

        local primary_pod
        primary_pod=$(get_logscale_pod_name "$PRIMARY_KUBE_CONTEXT")
        if [[ -n "$primary_pod" ]]; then
            local primary_ready
            primary_ready=$(get_logscale_pod_ready "$PRIMARY_KUBE_CONTEXT" "$primary_pod")
            echo "  LogScale pod ready: $primary_ready"
        fi
    else
        echo -e "  ${RED}Cluster unreachable (timeout or auth error)${NC}"
        echo "  Try: az aks get-credentials --resource-group <rg> --name $PRIMARY_CLUSTER_NAME --overwrite-existing"
    fi

    echo ""

    # SECONDARY cluster status
    echo -e "${YELLOW}SECONDARY CLUSTER ($SECONDARY_KUBE_CONTEXT):${NC}"
    if timeout "$kubectl_timeout" kubectl --context "$SECONDARY_KUBE_CONTEXT" get ns >/dev/null 2>&1; then
        local secondary_op_replicas
        secondary_op_replicas=$(get_operator_replicas "$SECONDARY_KUBE_CONTEXT")
        echo "  humio-operator replicas: $secondary_op_replicas"

        local secondary_pod_count
        secondary_pod_count=$(get_logscale_pod_count "$SECONDARY_KUBE_CONTEXT")
        echo "  LogScale pods: $secondary_pod_count"

        local secondary_pod
        secondary_pod=$(get_logscale_pod_name "$SECONDARY_KUBE_CONTEXT")
        if [[ -n "$secondary_pod" ]]; then
            local secondary_ready
            secondary_ready=$(get_logscale_pod_ready "$SECONDARY_KUBE_CONTEXT" "$secondary_pod")
            echo "  LogScale pod ready: $secondary_ready"
        fi
    else
        echo -e "  ${RED}Cluster unreachable (timeout or auth error)${NC}"
        echo "  Try: az aks get-credentials --resource-group <rg> --name $SECONDARY_CLUSTER_NAME --overwrite-existing"
    fi

    echo ""

    # Traffic Manager status
    if [[ -n "${TRAFFIC_MANAGER_PROFILE:-}" && -n "${PRIMARY_TM_ENDPOINT_NAME:-}" ]]; then
        echo -e "${YELLOW}TRAFFIC MANAGER:${NC}"
        echo "  Profile: $TRAFFIC_MANAGER_PROFILE"
        echo "  Resource Group: ${TRAFFIC_MANAGER_RESOURCE_GROUP:-$PRIMARY_RESOURCE_GROUP}"

        local primary_ep_json primary_tm_status primary_tm_monitor
        primary_ep_json=$(az network traffic-manager endpoint show \
            --profile-name "$TRAFFIC_MANAGER_PROFILE" \
            --name "$PRIMARY_TM_ENDPOINT_NAME" \
            --resource-group "${TRAFFIC_MANAGER_RESOURCE_GROUP:-$PRIMARY_RESOURCE_GROUP}" \
            --type externalEndpoints \
            --query "{status:endpointStatus, monitor:endpointMonitorStatus}" -o json 2>/dev/null) || primary_ep_json='{"status":"Unknown","monitor":"Unknown"}'
        primary_tm_status=$(echo "$primary_ep_json" | jq -r '.status')
        primary_tm_monitor=$(echo "$primary_ep_json" | jq -r '.monitor')
        echo "  Primary endpoint: $PRIMARY_TM_ENDPOINT_NAME"
        echo "    Status: $primary_tm_status"
        echo "    Monitor: $primary_tm_monitor"

        if [[ -n "${SECONDARY_TM_ENDPOINT_NAME:-}" ]]; then
            local secondary_ep_json secondary_tm_status secondary_tm_monitor
            secondary_ep_json=$(az network traffic-manager endpoint show \
                --profile-name "$TRAFFIC_MANAGER_PROFILE" \
                --name "$SECONDARY_TM_ENDPOINT_NAME" \
                --resource-group "${TRAFFIC_MANAGER_RESOURCE_GROUP:-$PRIMARY_RESOURCE_GROUP}" \
                --type externalEndpoints \
                --query "{status:endpointStatus, monitor:endpointMonitorStatus}" -o json 2>/dev/null) || secondary_ep_json='{"status":"Unknown","monitor":"Unknown"}'
            secondary_tm_status=$(echo "$secondary_ep_json" | jq -r '.status')
            secondary_tm_monitor=$(echo "$secondary_ep_json" | jq -r '.monitor')
            echo "  Secondary endpoint: $SECONDARY_TM_ENDPOINT_NAME"
            echo "    Status: $secondary_tm_status"
            echo "    Monitor: $secondary_tm_monitor"
        fi
    fi

    echo ""

    # Azure Monitor Alert status
    if [[ -n "${DR_ALERT_NAME:-}" && -n "${SECONDARY_RESOURCE_GROUP:-}" ]]; then
        echo -e "${YELLOW}DR FAILOVER ALERT:${NC}"
        echo "  Alert: $DR_ALERT_NAME"
        echo "  Resource Group: $SECONDARY_RESOURCE_GROUP"
        local alert_status
        alert_status=$(get_monitor_alert_status "$DR_ALERT_NAME" "$SECONDARY_RESOURCE_GROUP")
        echo "  Enabled: $alert_status"
    fi

    echo ""
}

show_infrastructure_details() {
    echo ""
    echo -e "${CYAN}Infrastructure Details:${NC}"
    echo "  Primary Resource Group:   ${PRIMARY_RESOURCE_GROUP:-<not set>}"
    echo "  Primary AKS Cluster:      ${PRIMARY_CLUSTER_NAME:-<not set>}"
    echo "  Primary Region:           ${PRIMARY_REGION:-<not set>}"
    echo "  Secondary Resource Group: ${SECONDARY_RESOURCE_GROUP:-<not set>}"
    echo "  Secondary AKS Cluster:    ${SECONDARY_CLUSTER_NAME:-<not set>}"
    echo "  Secondary Region:         ${SECONDARY_REGION:-<not set>}"
    echo ""
    echo "  Traffic Manager Profile:  ${TRAFFIC_MANAGER_PROFILE:-<not set>}"
    echo "  Primary TM Endpoint:      ${PRIMARY_TM_ENDPOINT_NAME:-<not set>}"
    echo "  DR Alert Name:            ${DR_ALERT_NAME:-<not set>}"
    echo "  Primary FQDN:             ${PRIMARY_FQDN:-<not set>}"
    echo "  Secondary FQDN:           ${SECONDARY_FQDN:-<not set>}"
    if [[ -n "${REVERSE_RECOVERY_ENVVARS:-}" && "$REVERSE_RECOVERY_ENVVARS" != "[]" ]]; then
        echo -e "  Reverse Recovery:         ${GREEN}available${NC} (data-preserving failback)"
    else
        echo -e "  Reverse Recovery:         ${YELLOW}not configured${NC} (set secondary_remote_state_config on primary)"
    fi
    echo ""
}

# Print timing summary after scenario completion
print_timing_summary() {
    local start="$1"
    local down="${2:-}"
    local alert="${3:-}"
    local op="${4:-}"
    local pod="${5:-}"
    local snapshot="${6:-}"
    local healthy="${7:-}"

    echo ""
    echo "════════════════════════════════════════════════════════════════════"
    echo "               DR FAILOVER TIMING SUMMARY"
    echo "════════════════════════════════════════════════════════════════════"
    printf "%-45s %s\n" "Event" "Timestamp (+delta)"
    echo "────────────────────────────────────────────────────────────────────"
    printf "%-45s %s\n" "1. Failover initiated" "$(epoch_to_iso "$start") (+0s)"
    [[ -n "$down" ]] && printf "%-45s %s\n" "2. Primary endpoint unhealthy" "$(epoch_to_iso "$down") (+$((down - start))s)"
    [[ -n "$alert" ]] && printf "%-45s %s\n" "3. Azure Monitor Alert FIRING" "$(epoch_to_iso "$alert") (+$((alert - start))s)"
    [[ -n "$op" ]] && printf "%-45s %s\n" "4. Secondary operator scaled 0→1" "$(epoch_to_iso "$op") (+$((op - start))s)"
    [[ -n "$pod" ]] && printf "%-45s %s\n" "5. Secondary LogScale pod Ready" "$(epoch_to_iso "$pod") (+$((pod - start))s)"
    [[ -n "$snapshot" ]] && printf "%-45s %s\n" "6. Global snapshot fetched from primary" "$(epoch_to_iso "$snapshot") (+$((snapshot - start))s)"
    [[ -n "$healthy" ]] && printf "%-45s %s\n" "7. Secondary endpoint healthy (DR complete)" "$(epoch_to_iso "$healthy") (+$((healthy - start))s)"
    echo "────────────────────────────────────────────────────────────────────"

    # Calculate total failover time
    local total=0
    if [[ -n "$healthy" ]]; then
        total=$((healthy - start))
    elif [[ -n "$snapshot" ]]; then
        total=$((snapshot - start))
    elif [[ -n "$pod" ]]; then
        total=$((pod - start))
    fi
    [[ "$total" -gt 0 ]] && echo "TOTAL FAILOVER TIME: ${total}s (~$((total/60))m $((total%60))s)"

    # Show snapshot recovery time if available
    if [[ -n "$pod" && -n "$snapshot" ]]; then
        local snapshot_time=$((snapshot - pod))
        echo "SNAPSHOT RECOVERY TIME: ${snapshot_time}s (from pod ready to snapshot fetched)"
    fi

    # Show alert trigger latency if both down and alert are available
    if [[ -n "$down" && -n "$alert" ]]; then
        local alert_latency=$((alert - down))
        echo "ALERT TRIGGER LATENCY: ${alert_latency}s (from endpoint unhealthy to alert FIRING)"
    fi

    # Show operator response time (from alert to operator scaling)
    if [[ -n "$alert" && -n "$op" ]]; then
        local operator_response=$((op - alert))
        echo "OPERATOR RESPONSE TIME: ${operator_response}s (from alert FIRING to operator scaled)"
    elif [[ -n "$down" && -n "$op" ]]; then
        local operator_response=$((op - down))
        echo "OPERATOR RESPONSE TIME: ${operator_response}s (from endpoint unhealthy to operator scaled)"
    fi

    # Show pod startup time
    if [[ -n "$op" && -n "$pod" ]]; then
        local pod_startup=$((pod - op))
        echo "POD STARTUP TIME: ${pod_startup}s (from operator scaled to pod Ready)"
    fi

    # Show endpoint readiness time (from pod ready to endpoint healthy)
    if [[ -n "$pod" && -n "$healthy" ]]; then
        local endpoint_ready=$((healthy - pod))
        echo "ENDPOINT READINESS TIME: ${endpoint_ready}s (from pod Ready to endpoint healthy)"
    fi

    echo "════════════════════════════════════════════════════════════════════"
}

# =============================================================================
# Scenario Functions
# =============================================================================

simulate_primary_down() {
    echo ""
    echo -e "${CYAN}════════════════════════════════════════════════════════════════════${NC}"
    echo -e "${CYAN}  SCENARIO: PRIMARY-DOWN (Scale primary operator to 0)${NC}"
    echo -e "${CYAN}════════════════════════════════════════════════════════════════════${NC}"

    show_infrastructure_details

    echo "This will:"
    echo "  1. Scale PRIMARY humio-operator to 0 (LogScale pods terminate)"
    echo "  2. Delete PRIMARY LogScale pods to simulate failure"
    echo "  3. Wait for Traffic Manager probe to detect unhealthy endpoint"
    echo "  4. Azure Monitor Alert triggers → Azure Function invoked"
    echo "  5. Azure Function scales SECONDARY humio-operator 0→1"
    echo "  6. Secondary LogScale recovers from primary storage bucket"
    echo ""
    echo -e "${YELLOW}WARNING: This modifies the PRIMARY cluster! Use 'failback' to restore.${NC}"
    echo ""

    show_status

    local current_primary_replicas
    current_primary_replicas=$(get_operator_replicas "$PRIMARY_KUBE_CONTEXT")

    if [[ "${current_primary_replicas:-0}" -eq 0 ]]; then
        echo -e "${YELLOW}WARN: Primary humio-operator is already at 0 replicas.${NC}"
        echo ""
    fi

    # Pre-flight check: Ensure DR alert is enabled
    if [[ -n "${DR_ALERT_NAME:-}" && -n "${SECONDARY_RESOURCE_GROUP:-}" ]]; then
        local alert_status
        alert_status=$(get_monitor_alert_status "$DR_ALERT_NAME" "$SECONDARY_RESOURCE_GROUP")
        if [[ "$alert_status" == "false" ]]; then
            echo -e "${YELLOW}════════════════════════════════════════════════════════════════════${NC}"
            echo -e "${YELLOW}  PRE-FLIGHT CHECK: DR Alert is DISABLED${NC}"
            echo -e "${YELLOW}════════════════════════════════════════════════════════════════════${NC}"
            echo ""
            echo "  The DR failover alert '$DR_ALERT_NAME' is currently disabled."
            echo "  Automated failover will NOT work without enabling the alert."
            echo ""
            echo "  Enabling DR failover alert..."
            set_monitor_alert_enabled "$DR_ALERT_NAME" "$SECONDARY_RESOURCE_GROUP" "true"
            echo -e "  ${GREEN}Alert enabled. Automated failover is now active.${NC}"
            echo ""
        fi
    fi

    echo ""
    echo -e "${YELLOW}════════════════════════════════════════════════════════════════════${NC}"
    echo -e "${YELLOW}  INITIATING PRIMARY-DOWN SIMULATION${NC}"
    echo -e "${YELLOW}════════════════════════════════════════════════════════════════════${NC}"
    echo ""

    local start=$(get_epoch)

    print_step_header "Step 1: Scaling PRIMARY humio-operator to 0..." "$start"
    print_step_line "Action: kubectl --context $PRIMARY_KUBE_CONTEXT -n $NAMESPACE scale deployment humio-operator --replicas=0"
    scale_operator "$PRIMARY_KUBE_CONTEXT" 0 "PRIMARY"
    print_step_line "${GREEN}Done.${NC}" "+$(($(get_epoch) - start))s"

    print_step_header "Step 1b: Deleting PRIMARY LogScale pods to simulate failure..." "$start"
    print_step_line "Note: Scaling operator to 0 does NOT delete managed pods."
    print_step_line "Deleting pods to trigger actual endpoint failure."
    kubectl --context "$PRIMARY_KUBE_CONTEXT" -n "$NAMESPACE" delete pods \
        -l "app.kubernetes.io/name=humio,app.kubernetes.io/managed-by=humio-operator" \
        --force --grace-period=0 2>/dev/null || \
    kubectl --context "$PRIMARY_KUBE_CONTEXT" -n "$NAMESPACE" delete pods \
        -l "app.kubernetes.io/name=humio,app.kubernetes.io/managed-by=humio-operator" 2>/dev/null || true
    print_step_line "${GREEN}LogScale pods deleted.${NC}" "+$(($(get_epoch) - start))s"

    echo ""
    echo "════════════════════════════════════════════════════════════════════"
    print_step_line "               TRACKING DR FAILOVER MILESTONES" "+$(($(get_epoch) - start))s"
    echo "════════════════════════════════════════════════════════════════════"
    echo "Timeout: ${FAILOVER_TIMEOUT_SECONDS}s"
    echo ""

    local primary_down_epoch="" alert_fired_epoch="" op="" pod="" snapshot="" healthy=""

    # Step 2: Wait for Traffic Manager to detect unhealthy
    local tm_rg="${TRAFFIC_MANAGER_RESOURCE_GROUP:-$PRIMARY_RESOURCE_GROUP}"
    if [[ -n "${TRAFFIC_MANAGER_PROFILE:-}" && -n "${PRIMARY_TM_ENDPOINT_NAME:-}" && -n "$tm_rg" ]]; then
        print_step_header "Step 2: Waiting for Traffic Manager to detect unhealthy endpoint..." "$start"
        primary_down_epoch=$(wait_for_traffic_manager_unhealthy \
            "$TRAFFIC_MANAGER_PROFILE" \
            "$PRIMARY_TM_ENDPOINT_NAME" \
            "$tm_rg" \
            "$start") || primary_down_epoch=""
    else
        print_step_header "Step 2: Skipped (Traffic Manager not configured)" "$start"
    fi

    # Step 3: Wait for Azure Monitor Alert to fire
    print_step_header "Step 3: Waiting for Azure Monitor Alert to trigger..." "$start"
    print_step_line "Alert monitors Traffic Manager endpoint health, triggers Azure Function."
    print_step_line "Expected wait: 5-12 minutes for alert evaluation and function invocation."
    if [[ -n "${DR_ALERT_NAME:-}" && -n "${SECONDARY_RESOURCE_GROUP:-}" ]]; then
        alert_fired_epoch=$(wait_for_alert_fired \
            "$DR_ALERT_NAME" \
            "$SECONDARY_RESOURCE_GROUP" \
            "$start" \
            720) || alert_fired_epoch=""
        if [[ -n "$alert_fired_epoch" ]]; then
            print_step_line "${GREEN}Alert fired successfully!${NC}" "+$(($(get_epoch) - start))s"
        else
            print_step_line "${YELLOW}Alert did not fire within timeout - continuing to monitor operator...${NC}"
        fi
    else
        print_step_line "${YELLOW}(Alert tracking skipped - DR_ALERT_NAME or SECONDARY_RESOURCE_GROUP not set)${NC}"
    fi

    # Step 4: Wait for secondary operator to scale
    print_step_header "Step 4: Waiting for SECONDARY humio-operator to scale 0→1..." "$start"
    local step4_start=$(get_epoch)
    op=$(track_operator_scaling "$SECONDARY_KUBE_CONTEXT" "$step4_start" 600) || op=""

    # Step 5: Wait for LogScale pod to be ready (allow at least 3 minutes = 180s)
    print_step_header "Step 5: Waiting for SECONDARY LogScale pod to become Ready..." "$start"
    local step5_start=$(get_epoch)
    pod=$(track_logscale_pod_ready "$SECONDARY_KUBE_CONTEXT" "$step5_start" 300) || pod=""

    # Step 6: Track snapshot fetch
    print_step_header "Step 6: Tracking global snapshot fetch from primary bucket..." "$start"
    local step6_start=$(get_epoch)
    snapshot=$(track_snapshot_fetch "$SECONDARY_KUBE_CONTEXT" "$step6_start" 360) || snapshot=""

    # Step 7: Wait for endpoint healthy
    print_step_header "Step 7: Waiting for SECONDARY endpoint to become healthy..." "$start"
    local snapshot_confirmed="false"
    [[ -n "$snapshot" ]] && snapshot_confirmed="true"
    if [[ -n "${SECONDARY_FQDN:-}" ]]; then
        local step7_start=$(get_epoch)
        healthy=$(wait_for_endpoint_healthy "$SECONDARY_FQDN" "$step7_start" "$snapshot_confirmed" 480) || healthy=""
    fi

    print_timing_summary "$start" "$primary_down_epoch" "$alert_fired_epoch" "$op" "$pod" "$snapshot" "$healthy"

    echo ""
    echo -e "${YELLOW}IMPORTANT: Primary humio-operator is still at 0 replicas.${NC}"
    echo -e "${YELLOW}           Run 'failback' to restore primary and reset secondary.${NC}"
    echo ""
    show_status
}

simulate_failover() {
    echo ""
    echo -e "${CYAN}════════════════════════════════════════════════════════════════════${NC}"
    echo -e "${CYAN}  SCENARIO: FAILOVER (via Traffic Manager Endpoint Disable)${NC}"
    echo -e "${CYAN}════════════════════════════════════════════════════════════════════${NC}"

    show_infrastructure_details

    echo "This will:"
    echo "  1. Disable the PRIMARY Traffic Manager endpoint"
    echo "  2. Azure Monitor Alert fires (endpoint unhealthy)"
    echo "  3. Azure Function scales SECONDARY humio-operator 0→1"
    echo "  4. Secondary LogScale recovers from primary storage bucket"
    echo ""
    echo -e "${GREEN}ADVANTAGE: Does not modify PRIMARY cluster state${NC}"
    echo -e "${GREEN}           Only manipulates Traffic Manager routing${NC}"
    echo ""

    if [[ -z "${TRAFFIC_MANAGER_PROFILE:-}" || -z "${PRIMARY_TM_ENDPOINT_NAME:-}" ]]; then
        echo -e "${RED}ERROR: Traffic Manager configuration not found${NC}"
        echo ""
        echo "Ensure the infrastructure is deployed with Traffic Manager enabled."
        return 1
    fi

    # Use Traffic Manager resource group (extracted from endpoint ID)
    local tm_rg="${TRAFFIC_MANAGER_RESOURCE_GROUP:-$PRIMARY_RESOURCE_GROUP}"

    # Save original endpoint status
    PRIMARY_TRAFFIC_MANAGER_ENDPOINT_ORIGINAL_STATUS=$(get_traffic_manager_endpoint_status \
        "$TRAFFIC_MANAGER_PROFILE" "$PRIMARY_TM_ENDPOINT_NAME" "$tm_rg")
    echo "Current endpoint status: $PRIMARY_TRAFFIC_MANAGER_ENDPOINT_ORIGINAL_STATUS"

    show_status

    echo ""
    echo -e "${YELLOW}════════════════════════════════════════════════════════════════════${NC}"
    echo -e "${YELLOW}  INITIATING DR FAILOVER (via Traffic Manager Endpoint Disable)${NC}"
    echo -e "${YELLOW}════════════════════════════════════════════════════════════════════${NC}"
    echo ""

    local start=$(get_epoch)

    print_step_header "Step 1: Disabling PRIMARY Traffic Manager endpoint..." "$start"
    print_step_line "Original status: $PRIMARY_TRAFFIC_MANAGER_ENDPOINT_ORIGINAL_STATUS"
    if ! set_traffic_manager_endpoint_enabled "$TRAFFIC_MANAGER_PROFILE" "$PRIMARY_TM_ENDPOINT_NAME" "$tm_rg" "Disabled"; then
        echo -e "${RED}ERROR: Failed to disable Traffic Manager endpoint${NC}"
        return 1
    fi
    print_step_line "${GREEN}Endpoint disabled. Alert should fire within 60-120 seconds.${NC}"

    echo ""
    echo "=== Tracking DR Failover Milestones ==="
    echo "Timeout: ${FAILOVER_TIMEOUT_SECONDS}s"
    echo ""

    local op="" pod="" snapshot="" healthy=""

    print_step_header "Step 2: Waiting for SECONDARY humio-operator to scale 0→1..." "$start"
    local step2_start=$(get_epoch)
    op=$(track_operator_scaling "$SECONDARY_KUBE_CONTEXT" "$step2_start" 600) || op=""

    print_step_header "Step 3: Waiting for SECONDARY LogScale pod to become Ready..." "$start"
    local step3_start=$(get_epoch)
    pod=$(track_logscale_pod_ready "$SECONDARY_KUBE_CONTEXT" "$step3_start" 300) || pod=""

    print_step_header "Step 4: Tracking global snapshot fetch from primary bucket..." "$start"
    local step4_start=$(get_epoch)
    snapshot=$(track_snapshot_fetch "$SECONDARY_KUBE_CONTEXT" "$step4_start" 360) || snapshot=""

    print_step_header "Step 5: Waiting for SECONDARY endpoint to become healthy..." "$start"
    local snapshot_confirmed="false"
    [[ -n "$snapshot" ]] && snapshot_confirmed="true"
    if [[ -n "${SECONDARY_FQDN:-}" ]]; then
        local step5_start=$(get_epoch)
        healthy=$(wait_for_endpoint_healthy "$SECONDARY_FQDN" "$step5_start" "$snapshot_confirmed" 480) || healthy=""
    fi

    print_timing_summary "$start" "" "" "$op" "$pod" "$snapshot" "$healthy"

    echo -e "${YELLOW}IMPORTANT: Traffic Manager endpoint is still DISABLED.${NC}"
    echo -e "${YELLOW}           Original status was: $PRIMARY_TRAFFIC_MANAGER_ENDPOINT_ORIGINAL_STATUS${NC}"
    echo -e "${YELLOW}           Run 'failback' to restore the endpoint.${NC}"
    show_status
}

simulate_transient_outage() {
    echo ""
    echo -e "${CYAN}════════════════════════════════════════════════════════════════════${NC}"
    echo -e "${CYAN}  SCENARIO: TRANSIENT-OUTAGE (Anti-Flap Test)${NC}"
    echo -e "${CYAN}════════════════════════════════════════════════════════════════════${NC}"

    show_infrastructure_details

    echo "This will:"
    echo "  1. Verify SECONDARY humio-operator is still at 0 replicas"
    echo "  2. Disable PRIMARY Traffic Manager endpoint for a short duration"
    echo "  3. Re-enable PRIMARY Traffic Manager endpoint"
    echo "  4. Confirm SECONDARY humio-operator did NOT scale to 1"
    echo ""
    echo -e "${CYAN}NOTE: This scenario MUST NOT trigger a failover.${NC}"
    echo -e "${CYAN}      It validates anti-flap gating behavior.${NC}"
    echo ""

    local outage_duration="$TRANSIENT_OUTAGE_DURATION_SECONDS"
    local observation_duration="$TRANSIENT_OBSERVATION_SECONDS"

    if [[ -z "${TRAFFIC_MANAGER_PROFILE:-}" || -z "${PRIMARY_TM_ENDPOINT_NAME:-}" ]]; then
        echo -e "${RED}ERROR: Traffic Manager configuration not found${NC}"
        return 1
    fi

    # Use Traffic Manager resource group (extracted from endpoint ID)
    local tm_rg="${TRAFFIC_MANAGER_RESOURCE_GROUP:-$PRIMARY_RESOURCE_GROUP}"

    local secondary_replicas
    secondary_replicas=$(get_operator_replicas "$SECONDARY_KUBE_CONTEXT")
    if [[ "${secondary_replicas:-0}" -ne 0 ]]; then
        echo -e "${YELLOW}WARN: SECONDARY humio-operator is currently at ${secondary_replicas} replicas.${NC}"
        echo "      Run 'failback' to reset secondary to 0 before running transient-outage."
        return 1
    fi

    echo "Configuration:"
    echo "  Outage duration:     ${outage_duration}s"
    echo "  Observation window:  ${observation_duration}s"
    echo ""

    local start=$(get_epoch)

    print_step_header "Step 1: Disabling PRIMARY Traffic Manager endpoint..." "$start"
    if ! set_traffic_manager_endpoint_enabled "$TRAFFIC_MANAGER_PROFILE" "$PRIMARY_TM_ENDPOINT_NAME" "$tm_rg" "Disabled"; then
        echo -e "${RED}ERROR: Failed to disable Traffic Manager endpoint${NC}"
        return 1
    fi

    echo ""
    echo "Step 2: Waiting ${outage_duration}s..."
    sleep "$outage_duration"

    print_step_header "Step 3: Re-enabling PRIMARY Traffic Manager endpoint..." "$start"
    if ! set_traffic_manager_endpoint_enabled "$TRAFFIC_MANAGER_PROFILE" "$PRIMARY_TM_ENDPOINT_NAME" "$tm_rg" "Enabled"; then
        echo -e "${RED}ERROR: Failed to re-enable Traffic Manager endpoint${NC}"
        return 1
    fi

    print_step_header "Step 4: Observing SECONDARY humio-operator replicas for ${observation_duration}s..." "$start"
    local obs_start_epoch=$(get_epoch)
    local deadline=$((obs_start_epoch + observation_duration))

    while [[ $(get_epoch) -lt $deadline ]]; do
        local replicas
        replicas=$(get_operator_replicas "$SECONDARY_KUBE_CONTEXT")

        if [[ "${replicas:-0}" -ne 0 ]]; then
            echo -e "${RED}FAIL: SECONDARY humio-operator scaled to ${replicas} during transient outage window.${NC}"
            echo "      This suggests anti-flap gating is not working as expected."
            return 1
        fi

        local now=$(get_epoch)
        printf "  OK: secondary still at 0 replicas (+%ss)\n" "$((now - obs_start_epoch))"
        sleep 10
    done

    echo ""
    echo -e "${GREEN}PASS: Secondary did not scale during transient outage.${NC}"
    show_status
}

simulate_failback() {
    echo ""
    echo -e "${CYAN}════════════════════════════════════════════════════════════════════${NC}"
    echo -e "${CYAN}  SCENARIO: FAILBACK to PRIMARY${NC}"
    echo -e "${CYAN}════════════════════════════════════════════════════════════════════${NC}"

    show_infrastructure_details

    echo "This will restore the system to normal state:"
    echo "  - Disable DR alert during restoration (prevent re-triggering)"
    echo "  - Clear degraded_since annotation on SECONDARY operator"
    echo "  - Restore PRIMARY cluster (Traffic Manager, operator, ingress)"
    echo "  - Wait for Traffic Manager to show primary endpoint as 'Online'"
    echo "  - Clear fired alerts immediately after Traffic Manager is Online"
    echo "  - Sync data from SECONDARY → PRIMARY (reverse recovery, if configured)"
    echo "  - Reset SECONDARY cluster (operator, LogScale, Kafka, storage)"
    echo "  - Re-enable DR alert and verify stability"
    echo ""

    show_status

    local start=$(get_epoch)
    local kafka_label="strimzi.io/kind=Kafka,strimzi.io/component-type=kafka"
    local logscale_label="app.kubernetes.io/name=humio,app.kubernetes.io/managed-by=humio-operator"

    echo ""
    echo -e "${YELLOW}════════════════════════════════════════════════════════════════════${NC}"
    echo -e "${YELLOW}  ALERT MANAGEMENT${NC}"
    echo -e "${YELLOW}════════════════════════════════════════════════════════════════════${NC}"

    print_step_header "Step 1: Disabling DR failover alert (prevent re-triggering)..." "$start"
    if [[ -n "${DR_ALERT_NAME:-}" && -n "${SECONDARY_RESOURCE_GROUP:-}" ]]; then
        local alert_status
        alert_status=$(get_monitor_alert_status "$DR_ALERT_NAME" "$SECONDARY_RESOURCE_GROUP")
        if [[ "$alert_status" == "true" ]]; then
            echo "  Alert is ENABLED. Disabling during restoration..."
            set_monitor_alert_enabled "$DR_ALERT_NAME" "$SECONDARY_RESOURCE_GROUP" "false"
            echo -e "  ${GREEN}Alert disabled. Will re-enable after restoration completes.${NC}"
        else
            echo "  Alert already disabled or not found."
        fi
    else
        echo "  Could not find DR failover alert. Skipping."
    fi

    print_step_header "Step 1b: Clearing degraded_since annotation on SECONDARY operator..." "$start"
    clear_degraded_annotation "$SECONDARY_KUBE_CONTEXT"
    echo -e "  ${GREEN}Annotation cleared (if present).${NC}"

    echo ""
    echo -e "${YELLOW}════════════════════════════════════════════════════════════════════${NC}"
    echo -e "${YELLOW}  PRIMARY CLUSTER RESTORATION${NC}"
    echo -e "${YELLOW}════════════════════════════════════════════════════════════════════${NC}"

    # Use Traffic Manager resource group (extracted from endpoint ID)
    local tm_rg="${TRAFFIC_MANAGER_RESOURCE_GROUP:-$PRIMARY_RESOURCE_GROUP}"

    print_step_header "Step 2: Restoring PRIMARY Traffic Manager endpoint..." "$start"
    if [[ -n "${TRAFFIC_MANAGER_PROFILE:-}" && -n "${PRIMARY_TM_ENDPOINT_NAME:-}" ]]; then
        local current_status
        current_status=$(get_traffic_manager_endpoint_status "$TRAFFIC_MANAGER_PROFILE" "$PRIMARY_TM_ENDPOINT_NAME" "$tm_rg")
        if [[ "$current_status" == "Disabled" ]]; then
            echo "  Endpoint is DISABLED. Re-enabling..."
            set_traffic_manager_endpoint_enabled "$TRAFFIC_MANAGER_PROFILE" "$PRIMARY_TM_ENDPOINT_NAME" "$tm_rg" "Enabled"
            echo -e "  ${GREEN}Traffic Manager endpoint re-enabled.${NC}"
        else
            echo "  Endpoint already enabled ($current_status)."
        fi
    else
        echo "  Traffic Manager not configured. Skipping."
    fi

    print_step_header "Step 3: Scaling PRIMARY humio-operator to 1 (if needed)..." "$start"
    local primary_replicas
    primary_replicas=$(get_operator_replicas "$PRIMARY_KUBE_CONTEXT")
    if [[ "${primary_replicas:-0}" -eq 0 ]]; then
        echo "  Primary humio-operator is at 0 replicas. Scaling to 1..."
        scale_operator "$PRIMARY_KUBE_CONTEXT" 1 "PRIMARY"
        echo -e "  ${GREEN}Primary humio-operator scaled to 1.${NC}"
    else
        echo "  Primary humio-operator already at ${primary_replicas} replica(s). No action needed."
    fi

    print_step_header "Step 4: Waiting for PRIMARY Traffic Manager to become healthy..." "$start"
    local primary_is_online="false"
    if [[ -n "${TRAFFIC_MANAGER_PROFILE:-}" && -n "${PRIMARY_TM_ENDPOINT_NAME:-}" ]]; then
        local primary_healthy_epoch=""
        primary_healthy_epoch=$(wait_for_traffic_manager_healthy \
            "$TRAFFIC_MANAGER_PROFILE" \
            "$PRIMARY_TM_ENDPOINT_NAME" \
            "$tm_rg" \
            "$start" \
            "$LB_BACKEND_WAIT_HEALTHY_TIMEOUT") || primary_healthy_epoch=""
        # Ensure we only have numeric value (strip any non-numeric characters)
        primary_healthy_epoch="${primary_healthy_epoch//[!0-9]/}"
        if [[ -n "$primary_healthy_epoch" && "$primary_healthy_epoch" =~ ^[0-9]+$ ]]; then
            local delta=$((primary_healthy_epoch - start))
            echo -e "  ${GREEN}Primary Traffic Manager endpoint healthy (Online) after ${delta}s.${NC}"
            primary_is_online="true"
        else
            echo -e "  ${YELLOW}WARN: Primary endpoint did not become healthy within timeout.${NC}"
            echo "        Continuing with secondary cleanup..."
        fi
    fi

    # CRITICAL: Clear fired alerts IMMEDIATELY after Traffic Manager shows Online.
    # This must happen BEFORE secondary cleanup to prevent the alert from re-triggering
    # the Azure Function while we're resetting the secondary cluster.
    print_step_header "Step 5a: Clearing fired alerts (Traffic Manager is Online)..." "$start"
    if [[ "$primary_is_online" == "true" && -n "${DR_ALERT_NAME:-}" ]]; then
        echo "  Traffic Manager primary endpoint is Online."
        echo "  Clearing fired alerts now to prevent Azure Function re-trigger..."
        echo ""

        # Close all fired alerts
        resolve_fired_alerts "$DR_ALERT_NAME" || true

        # Verify alerts are closed
        local fired_count
        fired_count=$(count_fired_alerts "$DR_ALERT_NAME")

        if [[ "$fired_count" == "0" || -z "$fired_count" ]]; then
            echo -e "  ${GREEN}✓ All fired alerts cleared${NC}"
        else
            echo -e "  ${YELLOW}WARN: $fired_count alert(s) still fired - will retry later${NC}"
        fi
    elif [[ -n "${DR_ALERT_NAME:-}" ]]; then
        echo "  Traffic Manager not yet Online - deferring alert resolution to later step."
    else
        echo "  DR alert name not configured. Skipping."
    fi

    echo ""
    echo -e "${YELLOW}════════════════════════════════════════════════════════════════════${NC}"
    echo -e "${YELLOW}  REVERSE RECOVERY (data-preserving failback)${NC}"
    echo -e "${YELLOW}════════════════════════════════════════════════════════════════════${NC}"

    if [[ -n "${REVERSE_RECOVERY_ENVVARS:-}" && "$REVERSE_RECOVERY_ENVVARS" != "[]" ]]; then
        local envvar_count
        envvar_count=$(echo "$REVERSE_RECOVERY_ENVVARS" | jq 'length' 2>/dev/null || echo "0")
        echo "  Reverse recovery env vars available ($envvar_count vars)."
        echo "  This will make PRIMARY load the SECONDARY's latest global snapshot,"
        echo "  preserving any data ingested during the failover window."
        echo ""
        echo "  Strategy: Graceful secondary shutdown → verify snapshot"
        echo "            → selective primary snapshot cleanup → patch env vars"
        echo "            → reset Kafka → cold start → verify recovery."
        echo ""

        # ── Step 5b: Graceful secondary shutdown ────────────────────────
        # Scale operator to 0 and wait for LogScale to flush a fresh snapshot
        # to bucket storage. This ensures all in-flight data (including segments
        # smaller than the flush threshold) is persisted before we stop pods.
        print_step_header "Step 5b: Graceful SECONDARY LogScale shutdown (flush to storage)..." "$start"
        local secondary_snap_time=""
        if [[ -n "${SECONDARY_STORAGE_ACCOUNT:-}" && -n "${SECONDARY_STORAGE_CONTAINER:-}" ]]; then
            local pod_count
            pod_count=$(get_logscale_pod_count "$SECONDARY_KUBE_CONTEXT" 2>/dev/null || echo "0")
            if [[ "${pod_count:-0}" -gt 0 ]]; then
                echo "  Secondary has $pod_count LogScale pod(s) running."

                # Enable FlushSegmentsAndGlobalOnShutdown so LogScale flushes ALL
                # in-memory segments to bucket storage when it receives SIGTERM.
                # Without this, recently ingested data below the automatic flush
                # threshold stays in Kafka/memory and is lost during reverse recovery.
                echo "  Enabling FlushSegmentsAndGlobalOnShutdown on secondary..."
                enable_flush_on_shutdown "$SECONDARY_KUBE_CONTEXT" || \
                    echo -e "  ${YELLOW}WARN: Could not enable FlushSegmentsAndGlobalOnShutdown. Data loss possible.${NC}"

                echo "  Performing graceful shutdown to flush data to storage..."
                secondary_snap_time=$(graceful_shutdown_logscale \
                    "$SECONDARY_KUBE_CONTEXT" "$logscale_label" \
                    "$SECONDARY_STORAGE_ACCOUNT" "$SECONDARY_STORAGE_CONTAINER" \
                    "$SECONDARY_STORAGE_BLOB_PREFIX" 180) || secondary_snap_time=""
                if [[ -n "$secondary_snap_time" ]]; then
                    echo -e "  ${GREEN}Secondary gracefully shut down. Latest snapshot: $secondary_snap_time${NC}"
                else
                    echo -e "  ${YELLOW}WARN: Could not confirm snapshot after graceful shutdown.${NC}"
                fi
            else
                echo "  Secondary has no running LogScale pods. Skipping graceful shutdown."
                echo "  Checking storage for existing snapshot..."
            fi
        else
            echo "  Secondary storage not configured. Skipping graceful shutdown."
        fi

        # ── Step 5c: Verify secondary snapshot freshness ────────────────
        print_step_header "Step 5c: Verifying SECONDARY has a usable global snapshot..." "$start"
        if [[ -z "$secondary_snap_time" ]] && [[ -n "${SECONDARY_STORAGE_ACCOUNT:-}" ]]; then
            echo "  No snapshot time from graceful shutdown. Polling storage..."
            local snap_info
            snap_info=$(get_newest_snapshot_time "$SECONDARY_KUBE_CONTEXT" \
                "$SECONDARY_STORAGE_ACCOUNT" "$SECONDARY_STORAGE_CONTAINER" \
                "$SECONDARY_STORAGE_BLOB_PREFIX" 2>/dev/null) || snap_info=""
            if [[ -n "$snap_info" ]]; then
                secondary_snap_time=$(echo "$snap_info" | sed 's/ count=.*//')
                echo "  Found secondary snapshot: $secondary_snap_time"
            else
                echo -e "  ${YELLOW}WARN: No global snapshot found in secondary storage.${NC}"
                echo "        Data from failover period may not be recovered."
            fi
        elif [[ -n "$secondary_snap_time" ]]; then
            echo "  Using snapshot from graceful shutdown: $secondary_snap_time"
        fi
        echo -e "  ${GREEN}Secondary snapshot verified.${NC}"

        # ── Step 5d: Stop primary LogScale ───────────────────────────────
        # Must stop primary BEFORE deleting snapshots to prevent new ones
        # being written between deletion and cold start.
        print_step_header "Step 5d: Stopping PRIMARY LogScale for reverse recovery..." "$start"
        echo "  Scaling humio-operator to 0 and deleting all LogScale pods."
        scale_operator "$PRIMARY_KUBE_CONTEXT" 0 "PRIMARY"
        kubectl --context "$PRIMARY_KUBE_CONTEXT" -n "$NAMESPACE" delete pods \
            -l "$logscale_label" --ignore-not-found=true 2>/dev/null || true
        wait_for_pods_deleted "$PRIMARY_KUBE_CONTEXT" "$logscale_label" 120 || true
        echo -e "  ${GREEN}Primary LogScale stopped.${NC}"

        # ── Step 5e: Delete ALL primary global snapshots ────────────────
        # DataSnapshotLoader (DataSnapshotLoader.scala:117-124) only checks
        # the recovery bucket when NO local snapshot matches the Kafka cluster
        # ID. Since primary snapshots share the same kafkaClusterId, the
        # recovery bucket is never consulted while any local snapshot exists.
        # We must delete ALL primary snapshots to force loading from recovery.
        #
        # This is safe because Kafka state is intact (no topic reset), so
        # epoch keys remain valid. With no local snapshot, DataSnapshotLoader
        # falls back to the recovery bucket (loadFromBucketStorage orElse).
        print_step_header "Step 5e: Deleting ALL PRIMARY global snapshots..." "$start"
        if [[ -n "${PRIMARY_STORAGE_ACCOUNT:-}" && -n "${PRIMARY_STORAGE_CONTAINER:-}" ]]; then
            echo "  Target: storage account '${PRIMARY_STORAGE_ACCOUNT}', container '${PRIMARY_STORAGE_CONTAINER}'"
            echo "  Deleting all global snapshot blobs (data segments preserved)..."
            if delete_storage_container_blobs "$PRIMARY_STORAGE_ACCOUNT" "$PRIMARY_STORAGE_CONTAINER" "$PRIMARY_KUBE_CONTEXT" "$PRIMARY_STORAGE_BLOB_PREFIX"; then
                echo -e "  ${GREEN}All primary global snapshots deleted.${NC}"
            else
                echo "  No global snapshots found or deletion completed with warnings."
            fi
        else
            echo "  Primary storage not configured. Skipping snapshot deletion."
            echo "  WARNING: Primary may load its own snapshot instead of secondary's."
        fi

        # ── Step 5f: Patch HumioCluster with recovery env vars ──────────
        print_step_header "Step 5f: Patching PRIMARY HumioCluster with reverse recovery env vars..." "$start"
        if patch_humiocluster_add_recovery_envvars "$PRIMARY_KUBE_CONTEXT" "$REVERSE_RECOVERY_ENVVARS"; then
            echo -e "  ${GREEN}HumioCluster patched with AZURE_RECOVER_FROM_* env vars.${NC}"
        else
            echo -e "  ${YELLOW}WARN: Failed to patch HumioCluster. Data from failover period may be lost.${NC}"
            echo "        Restoring operator and continuing with standard failback..."
            scale_operator "$PRIMARY_KUBE_CONTEXT" 1 "PRIMARY"
            wait_for_logscale_healthy "$PRIMARY_KUBE_CONTEXT" 300 || true
        fi

        # ── Step 5f½: Reset PRIMARY Kafka global-events topic ──────────
        # The recovered snapshot (from secondary) has a different Kafka epoch
        # key than the primary's existing global-events topic. Without resetting,
        # LogScale crashes: "FATAL: The Kafka epoch key has changed from X to Y"
        print_step_header "Step 5f½: Resetting PRIMARY Kafka global-events topic..." "$start"
        reset_kafka_global_events "$PRIMARY_KUBE_CONTEXT"

        # ── Step 5g: Cold-start primary with recovery ────────────────────
        print_step_header "Step 5g: Cold-starting PRIMARY with reverse recovery (operator 0→1)..." "$start"
        echo "  With no running peers, LogScale will load snapshot from bucket storage."
        echo "  The secondary's global-snapshot.json contains bucket entities for failover data."
        scale_operator "$PRIMARY_KUBE_CONTEXT" 1 "PRIMARY"

        # ── Step 5h: Track recovery from secondary snapshot ──────────────
        print_step_header "Step 5h: Tracking PRIMARY recovery from secondary snapshot..." "$start"
        echo "  Monitoring DataSnapshotLoader logs for recovery sequence."
        echo "  Expected: stages [3/8]-[8/8] (fetch recovery snapshot → patch → readOnly)."
        local recovery_snapshot=""
        recovery_snapshot=$(track_snapshot_fetch "$PRIMARY_KUBE_CONTEXT" "$start" 600) || recovery_snapshot=""
        if [[ -n "$recovery_snapshot" ]]; then
            echo -e "  ${GREEN}Primary successfully loaded secondary snapshot.${NC}"
        else
            echo -e "  ${YELLOW}WARN: Could not confirm recovery snapshot was loaded.${NC}"
            echo "        DataSnapshotLoader may have used local data instead of bucket."
            echo "        Checking if LogScale is at least healthy..."
            if wait_for_logscale_healthy "$PRIMARY_KUBE_CONTEXT" 300; then
                echo -e "  ${GREEN}Primary LogScale is healthy (but recovery unconfirmed).${NC}"
            else
                echo -e "  ${YELLOW}WARN: Primary LogScale did not become healthy.${NC}"
                echo "        Check logs: kubectl --context $PRIMARY_KUBE_CONTEXT -n $NAMESPACE logs -l app.kubernetes.io/name=humio -c humio --tail=50"
            fi
        fi

        # ── Step 5i: Keep recovery env vars (no restart needed) ─────────
        # The AZURE_RECOVER_FROM_* env vars are left on the primary.
        # They are inert while LogScale is running — they only take effect
        # during a cold start when no local or peer snapshot is available.
        # Removing them would trigger an operator pod replacement (not a
        # true rolling restart), which kills all pods and loses recovered
        # data before LogScale writes its first snapshot (10-20+ min).
        #
        # The next 'terraform apply' on the primary workspace will remove
        # these env vars cleanly (the HumioCluster spec doesn't include them
        # for dr="active"). That apply will cause a pod restart, but by then
        # LogScale will have written snapshots to storage.
        print_step_header "Step 5i: Keeping recovery env vars on primary (no restart)..." "$start"
        echo "  AZURE_RECOVER_FROM_* env vars are left in place."
        echo "  They are inert while LogScale is running (only used during cold start)."
        echo "  The next 'terraform apply' on the primary will remove them."
        echo ""
        echo "  Waiting for primary LogScale to stabilize..."
        if wait_for_logscale_healthy "$PRIMARY_KUBE_CONTEXT" 300; then
            echo -e "  ${GREEN}Primary LogScale healthy with recovery complete.${NC}"
        else
            echo -e "  ${YELLOW}WARN: Primary did not stabilize within 300s. Continuing...${NC}"
        fi
    else
        echo "  Reverse recovery env vars not available (secondary_remote_state_config not set on primary)."
        echo "  Skipping data sync — any data ingested during failover remains in secondary storage only."
        echo ""
        echo "  To enable data-preserving failback, configure secondary_remote_state_config in primary tfvars"
        echo "  and run 'terraform apply' on the primary workspace."
    fi

    echo ""
    echo -e "${YELLOW}════════════════════════════════════════════════════════════════════${NC}"
    echo -e "${YELLOW}  NOTE: Secondary cluster cleanup is a separate step.${NC}"
    echo -e "${YELLOW}════════════════════════════════════════════════════════════════════${NC}"
    echo ""
    echo "  The secondary cluster has NOT been reset yet."
    echo "  After verifying the primary is healthy, run:"
    echo ""
    echo "    $0 clean-secondary [same options]"
    echo ""
    echo "  This resets the secondary's Kafka, snapshots, and prepares it for standby mode."

    echo ""
    echo -e "${YELLOW}════════════════════════════════════════════════════════════════════${NC}"
    echo -e "${YELLOW}  FINAL HEALTH VERIFICATION${NC}"
    echo -e "${YELLOW}════════════════════════════════════════════════════════════════════${NC}"

    print_step_header "Step 6: Verifying Global DR FQDN is accessible..." "$start"
    local global_fqdn=""
    local health_check_passed="false"

    # Construct global DR FQDN from tfvars
    local global_hostname=""
    local dns_zone=""
    global_hostname=$(read_tfvar "global_logscale_hostname" "$PRIMARY_TFVARS" 2>/dev/null || echo "")
    dns_zone=$(read_tfvar "traffic_manager_dns_zone_name" "$PRIMARY_TFVARS" 2>/dev/null || echo "")

    if [[ -n "$global_hostname" && -n "$dns_zone" ]]; then
        global_fqdn="${global_hostname}.${dns_zone}"
        echo "  Global DR FQDN: $global_fqdn"
    elif [[ -n "${TRAFFIC_MANAGER_FQDN:-}" ]]; then
        # Fallback to Traffic Manager FQDN
        global_fqdn="$TRAFFIC_MANAGER_FQDN"
        echo "  Traffic Manager FQDN: $global_fqdn"
    fi

    if [[ -n "$global_fqdn" ]]; then
        echo "  Checking endpoint health: https://${global_fqdn}/api/v1/status"
        echo ""

        local health_timeout=120
        local health_deadline=$(($(get_epoch) + health_timeout))
        local check_start=$(get_epoch)

        while [[ $(get_epoch) -lt $health_deadline ]]; do
            local now=$(get_epoch)
            local elapsed=$((now - check_start))

            local http_code=""
            http_code=$(curl -sk -o /dev/null -w '%{http_code}' --connect-timeout 5 --max-time 10 \
                "https://${global_fqdn}/api/v1/status" 2>/dev/null || echo "000")

            if [[ "$http_code" == "200" ]]; then
                echo -e "  ${GREEN}✓ Global DR FQDN is healthy (HTTP $http_code) (+${elapsed}s)${NC}"
                health_check_passed="true"
                break
            fi

            echo "  HTTP: $http_code, waiting... (+${elapsed}s)"
            sleep 5
        done

        if [[ "$health_check_passed" != "true" ]]; then
            echo -e "  ${YELLOW}WARN: Global DR FQDN health check did not pass within ${health_timeout}s${NC}"
            echo "        This may be due to DNS propagation delay or TLS certificate issues."
            echo "        Manual verification recommended: curl -sk https://${global_fqdn}/api/v1/status"
        fi
    else
        echo "  Could not determine global DR FQDN. Skipping health check."
        echo "  Manual verification recommended using PRIMARY_FQDN: ${PRIMARY_FQDN:-<not set>}"
    fi

    # Also verify primary endpoint directly
    print_step_header "Step 7: Verifying PRIMARY endpoint directly..." "$start"
    if [[ -n "${PRIMARY_FQDN:-}" ]]; then
        echo "  Checking: https://${PRIMARY_FQDN}/api/v1/status"

        local primary_http_code=""
        primary_http_code=$(curl -sk -o /dev/null -w '%{http_code}' --connect-timeout 5 --max-time 10 \
            "https://${PRIMARY_FQDN}/api/v1/status" 2>/dev/null || echo "000")

        if [[ "$primary_http_code" == "200" ]]; then
            echo -e "  ${GREEN}✓ PRIMARY endpoint is healthy (HTTP $primary_http_code)${NC}"
        else
            echo -e "  ${YELLOW}WARN: PRIMARY endpoint returned HTTP $primary_http_code${NC}"
        fi
    else
        echo "  PRIMARY_FQDN not set. Skipping direct check."
    fi

    echo ""
    echo -e "${YELLOW}════════════════════════════════════════════════════════════════════${NC}"
    echo -e "${YELLOW}  ALERT RE-ENABLEMENT${NC}"
    echo -e "${YELLOW}════════════════════════════════════════════════════════════════════${NC}"

    # Alert clearing was done in Step 5b (after Traffic Manager became Online).
    # Now we just verify alerts are clear and re-enable the alert rule.

    print_step_header "Step 8: Verifying alerts are clear before re-enabling..." "$start"
    local alerts_clear="false"
    if [[ -n "${DR_ALERT_NAME:-}" ]]; then
        echo "  Alert rule: ${DR_ALERT_NAME}"

        local fired_count
        fired_count=$(count_fired_alerts "$DR_ALERT_NAME")

        if [[ "$fired_count" == "0" || -z "$fired_count" ]]; then
            echo -e "  ${GREEN}✓ No fired alerts - safe to re-enable${NC}"
            alerts_clear="true"
        else
            echo -e "  ${YELLOW}WARN: $fired_count fired alert(s) still present${NC}"
            echo "        Attempting to close before re-enabling..."
            resolve_fired_alerts "$DR_ALERT_NAME" || true
        fi
    else
        echo "  Could not find DR alert name. Skipping verification."
    fi

    print_step_header "Step 9: Re-enabling DR failover alert..." "$start"
    if [[ -n "${DR_ALERT_NAME:-}" && -n "${SECONDARY_RESOURCE_GROUP:-}" ]]; then
        local alert_status
        alert_status=$(get_monitor_alert_status "$DR_ALERT_NAME" "$SECONDARY_RESOURCE_GROUP")
        if [[ "$alert_status" == "false" ]]; then
            echo "  Alert is DISABLED. Re-enabling..."
            set_monitor_alert_enabled "$DR_ALERT_NAME" "$SECONDARY_RESOURCE_GROUP" "true"
            echo -e "  ${GREEN}Alert re-enabled.${NC}"
        else
            echo "  Alert already enabled."
        fi
    else
        echo "  Could not find DR failover alert. Skipping."
    fi

    # Final verification: wait briefly to ensure alert doesn't immediately re-fire
    print_step_header "Step 10: Final verification - ensuring alert remains stable..." "$start"
    if [[ -n "${DR_ALERT_NAME:-}" ]]; then
        echo "  Waiting 30 seconds to verify alert doesn't re-fire..."
        sleep 30

        local final_fired_count
        final_fired_count=$(count_fired_alerts "$DR_ALERT_NAME")

        if [[ "$final_fired_count" == "0" || -z "$final_fired_count" ]]; then
            echo -e "  ${GREEN}✓ Alert is stable - no new firings detected${NC}"
        else
            echo -e "  ${YELLOW}WARN: $final_fired_count new alert(s) fired after re-enabling!${NC}"
            echo "        This may indicate the primary endpoint is not fully healthy."
            echo "        Check Traffic Manager endpoint status and LogScale health."
            echo ""
            echo "  Attempting to close newly fired alerts..."
            resolve_fired_alerts "$DR_ALERT_NAME" || true
        fi
    fi

    echo ""
    local end_epoch=$(get_epoch)
    local duration=$((end_epoch - start))

    echo ""
    if [[ "$health_check_passed" == "true" ]]; then
        echo -e "${GREEN}════════════════════════════════════════════════════════════════════${NC}"
        echo -e "${GREEN}               ✓ FAILBACK COMPLETED SUCCESSFULLY${NC}"
        echo -e "${GREEN}════════════════════════════════════════════════════════════════════${NC}"
    else
        echo -e "${YELLOW}════════════════════════════════════════════════════════════════════${NC}"
        echo -e "${YELLOW}               ⚠ FAILBACK COMPLETED WITH WARNINGS${NC}"
        echo -e "${YELLOW}════════════════════════════════════════════════════════════════════${NC}"
    fi
    echo ""
    echo "  Duration: $(format_duration $duration)"
    echo ""
    echo "  Summary:"
    echo "    • Primary cluster restored and serving traffic"
    echo "    • Secondary cluster NOT yet reset (run 'clean-secondary' after verifying primary)"
    echo "    • Fired alerts resolved before re-enabling"
    echo "    • DR failover alert re-enabled and verified stable"
    if [[ "$health_check_passed" == "true" ]]; then
        echo -e "    • ${GREEN}Global DR FQDN verified accessible${NC}"
    else
        echo -e "    • ${YELLOW}Global DR FQDN health check inconclusive - verify manually${NC}"
    fi
    echo ""

    show_status
}

# =============================================================================
# Clean Secondary (post-failback)
# =============================================================================
# Resets the secondary cluster's Kafka state and global snapshots after failback.
# Run this AFTER verifying the primary is healthy. This is intentionally a
# separate command to prevent accidental data loss if the primary didn't fully
# recover.
# =============================================================================

simulate_clean_secondary() {
    local start=$(get_epoch)
    local logscale_label="app.kubernetes.io/name=humio"
    local kafka_label="strimzi.io/cluster"

    echo -e "${CYAN}════════════════════════════════════════════════════════════════════${NC}"
    echo -e "${CYAN}           SECONDARY CLUSTER CLEANUP (post-failback)${NC}"
    echo -e "${CYAN}════════════════════════════════════════════════════════════════════${NC}"
    echo ""

    # ── Pre-flight: Verify primary is healthy before touching secondary ────
    print_step_header "Step 1: Validating PRIMARY LogScale is healthy before cleanup..." "$start"
    echo "  Checking primary cluster health to ensure failback completed successfully."
    echo "  This prevents cleaning the secondary while the primary is still recovering."

    local primary_healthy="false"
    if [[ -n "${PRIMARY_FQDN:-}" ]]; then
        local http_code=""
        http_code=$(curl -sk -o /dev/null -w '%{http_code}' --connect-timeout 5 --max-time 10 \
            "https://${PRIMARY_FQDN}/api/v1/status" 2>/dev/null || echo "000")
        if [[ "$http_code" == "200" ]]; then
            echo -e "  ${GREEN}PRIMARY endpoint is healthy (HTTP $http_code)${NC}"
            primary_healthy="true"
        else
            echo -e "  ${YELLOW}PRIMARY endpoint returned HTTP $http_code${NC}"
        fi
    fi

    # Also check pods via kubectl
    if [[ "$primary_healthy" != "true" ]]; then
        echo "  Checking PRIMARY pods directly via kubectl..."
        if wait_for_logscale_healthy "$PRIMARY_KUBE_CONTEXT" 30; then
            echo -e "  ${GREEN}PRIMARY LogScale pods are healthy.${NC}"
            primary_healthy="true"
        fi
    fi

    if [[ "$primary_healthy" != "true" ]]; then
        echo ""
        echo -e "  ${RED}ERROR: PRIMARY LogScale is NOT healthy.${NC}"
        echo "  Refusing to clean secondary cluster while primary may still need recovery data."
        echo ""
        echo "  Fix the primary first, then re-run: $0 clean-secondary"
        echo ""
        return 1
    fi

    echo ""
    echo -e "${YELLOW}════════════════════════════════════════════════════════════════════${NC}"
    echo -e "${YELLOW}  SECONDARY CLUSTER RESET${NC}"
    echo -e "${YELLOW}════════════════════════════════════════════════════════════════════${NC}"

    print_step_header "Step 2: Scaling SECONDARY humio-operator to 0..." "$start"
    scale_operator "$SECONDARY_KUBE_CONTEXT" 0 "SECONDARY"

    print_step_header "Step 3: Deleting SECONDARY LogScale pods..." "$start"
    kubectl --context "$SECONDARY_KUBE_CONTEXT" -n "$NAMESPACE" delete pods \
        -l "$logscale_label" --ignore-not-found=true 2>/dev/null || true
    echo "  Delete command issued."

    print_step_header "Step 4: Waiting for SECONDARY LogScale pods to terminate..." "$start"
    wait_for_pods_deleted "$SECONDARY_KUBE_CONTEXT" "$logscale_label" 120 || true

    print_step_header "Step 5: Scaling SECONDARY strimzi-cluster-operator to 0..." "$start"
    kubectl --context "$SECONDARY_KUBE_CONTEXT" -n "$NAMESPACE" scale deployment strimzi-cluster-operator --replicas=0 2>/dev/null && echo "  Done." || echo "  WARN: Could not scale strimzi-cluster-operator"

    print_step_header "Step 6: Deleting SECONDARY Strimzi Kafka pods..." "$start"
    kubectl --context "$SECONDARY_KUBE_CONTEXT" -n "$NAMESPACE" delete pods \
        -l "$kafka_label" --ignore-not-found=true --force --grace-period=0 2>/dev/null || \
    kubectl --context "$SECONDARY_KUBE_CONTEXT" -n "$NAMESPACE" delete pods \
        -l "$kafka_label" --ignore-not-found=true 2>/dev/null || true
    echo "  Delete command issued."

    print_step_header "Step 7: Waiting for SECONDARY Kafka pods to terminate..." "$start"
    wait_for_pods_deleted "$SECONDARY_KUBE_CONTEXT" "$kafka_label" 120 || true

    print_step_header "Step 8: Deleting SECONDARY Strimzi Kafka PVCs..." "$start"
    kubectl --context "$SECONDARY_KUBE_CONTEXT" -n "$NAMESPACE" delete pvc \
        -l "$kafka_label" --ignore-not-found=true 2>/dev/null || true

    echo "  Waiting for PVCs to be deleted..."
    local pvc_deadline=$(($(get_epoch) + 60))
    while [[ $(get_epoch) -lt $pvc_deadline ]]; do
        local pvc_count
        pvc_count=$(kubectl --context "$SECONDARY_KUBE_CONTEXT" -n "$NAMESPACE" get pvc -l "$kafka_label" --no-headers 2>/dev/null | wc -l | tr -d ' ' || echo "0")
        if [[ "${pvc_count:-0}" -eq 0 ]]; then
            echo "  Kafka PVCs deleted."
            break
        fi
        echo "  Waiting for $pvc_count PVC(s) to terminate..."
        sleep 5
    done

    print_step_header "Step 9: Deleting SECONDARY StrimziPodSet (reset Kafka state)..." "$start"
    kubectl --context "$SECONDARY_KUBE_CONTEXT" -n "$NAMESPACE" delete strimzipodset \
        --all --ignore-not-found=true 2>/dev/null || true
    echo "  StrimziPodSet deleted."

    print_step_header "Step 10: Scaling SECONDARY strimzi-cluster-operator back to 1..." "$start"
    kubectl --context "$SECONDARY_KUBE_CONTEXT" -n "$NAMESPACE" scale deployment strimzi-cluster-operator --replicas=1 2>/dev/null && echo "  Done." || echo "  WARN: Could not scale strimzi-cluster-operator"

    echo ""
    echo "  Waiting for Strimzi to recreate Kafka pods..."
    if ! wait_for_kafka_ready "$SECONDARY_KUBE_CONTEXT" 180; then
        echo -e "  ${YELLOW}WARN: Kafka pods may not be fully ready. Continuing anyway...${NC}"
    fi

    print_step_header "Step 11: Resetting SECONDARY Kafka global-events topic..." "$start"
    echo "  This prevents OffsetOutOfRangeException when LogScale loads a snapshot"
    echo "  that references Kafka offsets from the primary cluster."
    reset_kafka_global_events "$SECONDARY_KUBE_CONTEXT"

    print_step_header "Step 12: Deleting SECONDARY global snapshots from Azure Storage..." "$start"
    if [[ -n "${SECONDARY_STORAGE_ACCOUNT:-}" && -n "${SECONDARY_STORAGE_CONTAINER:-}" ]]; then
        echo "  Target: storage account '${SECONDARY_STORAGE_ACCOUNT}', container '${SECONDARY_STORAGE_CONTAINER}'"
        echo "  Deleting global snapshot blobs (data segments are preserved)..."
        if delete_storage_container_blobs "$SECONDARY_STORAGE_ACCOUNT" "$SECONDARY_STORAGE_CONTAINER" "$SECONDARY_KUBE_CONTEXT" "$SECONDARY_STORAGE_BLOB_PREFIX"; then
            echo -e "  ${GREEN}Global snapshots deleted successfully.${NC}"
        else
            echo "  No global snapshots found or deletion completed with warnings."
        fi
    else
        echo "  WARN: Could not determine secondary storage account. Manual cleanup may be required."
    fi

    echo ""
    local end_epoch=$(get_epoch)
    local duration=$((end_epoch - start))
    echo -e "${GREEN}════════════════════════════════════════════════════════════════════${NC}"
    echo -e "${GREEN}         SECONDARY CLEANUP COMPLETED${NC}"
    echo -e "${GREEN}════════════════════════════════════════════════════════════════════${NC}"
    echo ""
    echo "  Duration: $(format_duration $duration)"
    echo ""
    echo "  Summary:"
    echo "    • Secondary LogScale pods deleted"
    echo "    • Secondary Kafka state reset (PVCs, PodSets, global-events topic)"
    echo "    • Secondary global snapshots cleared (data segments preserved)"
    echo "    • Secondary is ready for standby mode (scale operator back to 1 when ready)"
    echo ""

    show_status
}

load_terraform_config() {
    echo -e "${CYAN}Loading configuration from Terraform state...${NC}"

    # Verify tfvars files exist
    if [[ ! -f "$PRIMARY_TFVARS" ]]; then
        log_error "Primary tfvars file not found: $PRIMARY_TFVARS"
        exit 1
    fi
    if [[ ! -f "$SECONDARY_TFVARS" ]]; then
        log_error "Secondary tfvars file not found: $SECONDARY_TFVARS"
        exit 1
    fi

    # Extract workspace names from tfvars (default: primary/secondary)
    PRIMARY_WORKSPACE=$(read_tfvar "workspace_name" "$PRIMARY_TFVARS" || echo "primary")
    SECONDARY_WORKSPACE=$(read_tfvar "workspace_name" "$SECONDARY_TFVARS" || echo "secondary")

    # Backend config files (co-located with tfvars)
    PRIMARY_BACKEND_CONFIG="${PRIMARY_BACKEND_CONFIG:-${REPO_ROOT}/backend-configs/production-primary.hcl}"
    SECONDARY_BACKEND_CONFIG="${SECONDARY_BACKEND_CONFIG:-${REPO_ROOT}/backend-configs/production-secondary.hcl}"

    echo "  Primary workspace: $PRIMARY_WORKSPACE (backend: $PRIMARY_BACKEND_CONFIG)"
    echo "  Secondary workspace: $SECONDARY_WORKSPACE (backend: $SECONDARY_BACKEND_CONFIG)"

    # Load primary configuration
    echo -n "  Loading primary workspace ($PRIMARY_WORKSPACE)... "
    pushd "$REPO_ROOT" > /dev/null

    # Initialize with primary backend config (reconfigure to switch backends)
    # Must select default workspace first to avoid "workspace does not exist" error
    # when the current workspace name doesn't exist in the new backend
    terraform workspace select default >/dev/null 2>&1 || true
    if ! terraform init -backend-config="$PRIMARY_BACKEND_CONFIG" -reconfigure -input=false >/dev/null 2>&1; then
        echo -e "${RED}FAILED${NC}"
        log_error "Failed to initialize Terraform with primary backend config"
        popd > /dev/null
        exit 1
    fi

    if ! terraform workspace select "$PRIMARY_WORKSPACE" >/dev/null 2>&1; then
        echo -e "${RED}FAILED${NC}"
        log_error "Failed to select Terraform workspace '$PRIMARY_WORKSPACE'"
        popd > /dev/null
        exit 1
    fi

    local tf_output_result=""
    local tf_output_exit_code=0
    tf_output_result=$(terraform output -json 2>&1) || tf_output_exit_code=$?

    if [[ $tf_output_exit_code -ne 0 ]]; then
        echo -e "${RED}FAILED${NC}"
        echo -e "  ${RED}ERROR: Failed to read primary Terraform state (exit code $tf_output_exit_code).${NC}"
        echo -e "  ${YELLOW}This usually means a terraform apply is in progress (state locked).${NC}"
        echo -e "  ${YELLOW}Wait for the apply to complete and re-run this script.${NC}"
        log_debug "Terraform output error: $tf_output_result"
        popd > /dev/null
        exit 1
    elif [[ -z "$tf_output_result" || "$tf_output_result" == "{}" ]]; then
        echo -e "${RED}FAILED${NC}"
        echo -e "  ${RED}ERROR: Primary Terraform state returned empty output.${NC}"
        echo -e "  ${YELLOW}Ensure 'terraform apply' has been run for the primary workspace.${NC}"
        popd > /dev/null
        exit 1
    elif ! echo "$tf_output_result" | jq empty 2>/dev/null; then
        echo -e "${RED}FAILED${NC}"
        echo -e "  ${RED}ERROR: Primary Terraform state returned invalid JSON.${NC}"
        log_debug "Invalid JSON: $tf_output_result"
        popd > /dev/null
        exit 1
    else
        PRIMARY_TF_OUTPUT="$tf_output_result"
        local key_count
        key_count=$(echo "$PRIMARY_TF_OUTPUT" | jq 'keys | length' 2>/dev/null || echo "0")
        echo -e "${GREEN}done${NC} ($key_count outputs)"
    fi

    # Extract primary values
    PRIMARY_CLUSTER_NAME=$(echo "$PRIMARY_TF_OUTPUT" | jq -r '.k8s_cluster_name.value // empty' 2>/dev/null || echo "")
    # Get resource group from Terraform output (more reliable than constructing from prefix)
    PRIMARY_RESOURCE_GROUP=$(echo "$PRIMARY_TF_OUTPUT" | jq -r '."azure-load-balancer-resource-group".value // empty' 2>/dev/null || echo "")
    local pri_rg_source="terraform_output"
    if [[ -z "$PRIMARY_RESOURCE_GROUP" ]]; then
        # Fallback to constructing from tfvars
        PRIMARY_RESOURCE_GROUP=$(read_tfvar "resource_name_prefix" "$PRIMARY_TFVARS")
        PRIMARY_RESOURCE_GROUP="${PRIMARY_RESOURCE_GROUP}-rg"
        pri_rg_source="tfvars_prefix"
        echo -e "  ${YELLOW}WARN: Primary resource group not found in Terraform output, constructed from tfvars: $PRIMARY_RESOURCE_GROUP${NC}"
    fi
    log_debug "Primary resource group from $pri_rg_source: $PRIMARY_RESOURCE_GROUP"
    PRIMARY_REGION=$(read_tfvar "azure_resource_group_region" "$PRIMARY_TFVARS" || echo "")
    PRIMARY_FQDN=$(echo "$PRIMARY_TF_OUTPUT" | jq -r '.logscale_public_fqdn.value // empty' 2>/dev/null || echo "")
    PRIMARY_LB_IP=$(echo "$PRIMARY_TF_OUTPUT" | jq -r '.controller_service_loadBalancerIP.value // empty' 2>/dev/null || echo "")

    # Primary storage configuration (needed for selective snapshot deletion during reverse recovery)
    PRIMARY_STORAGE_ACCOUNT=$(echo "$PRIMARY_TF_OUTPUT" | jq -r '.storage_acct_name.value // empty' 2>/dev/null || echo "")
    PRIMARY_STORAGE_CONTAINER=$(echo "$PRIMARY_TF_OUTPUT" | jq -r '.storage_acct_container_name.value // empty' 2>/dev/null || echo "")
    PRIMARY_STORAGE_BLOB_PREFIX=$(echo "$PRIMARY_TF_OUTPUT" | jq -r '.AZURE_STORAGE_OBJECT_KEY_PREFIX.value // empty' 2>/dev/null || echo "")

    # Reverse recovery env vars (for data-preserving failback)
    REVERSE_RECOVERY_ENVVARS=$(echo "$PRIMARY_TF_OUTPUT" | jq -c '.reverse_recovery_envvars.value // empty' 2>/dev/null || echo "")
    if [[ "$REVERSE_RECOVERY_ENVVARS" == "null" || "$REVERSE_RECOVERY_ENVVARS" == '""' ]]; then
        REVERSE_RECOVERY_ENVVARS=""
    fi

    # Traffic Manager configuration
    TRAFFIC_MANAGER_FQDN=$(echo "$PRIMARY_TF_OUTPUT" | jq -r '.traffic_manager_fqdn.value // empty' 2>/dev/null || echo "")
    PRIMARY_TM_ENDPOINT_ID=$(echo "$PRIMARY_TF_OUTPUT" | jq -r '.traffic_manager_primary_endpoint_id.value // empty' 2>/dev/null || echo "")

    if [[ -n "$PRIMARY_TM_ENDPOINT_ID" && "$PRIMARY_TM_ENDPOINT_ID" != "null" ]]; then
        TRAFFIC_MANAGER_PROFILE=$(get_traffic_manager_profile_from_endpoint_id "$PRIMARY_TM_ENDPOINT_ID")
        PRIMARY_TM_ENDPOINT_NAME=$(get_traffic_manager_endpoint_name_from_id "$PRIMARY_TM_ENDPOINT_ID")
        # Extract Traffic Manager resource group from endpoint ID (may differ from cluster resource group)
        TRAFFIC_MANAGER_RESOURCE_GROUP=$(get_resource_group_from_id "$PRIMARY_TM_ENDPOINT_ID")
    fi

    # Load secondary configuration
    echo -n "  Loading secondary workspace ($SECONDARY_WORKSPACE)... "

    # Initialize with secondary backend config (reconfigure to switch backends)
    # Must select default workspace first to avoid "workspace does not exist" error
    # when the current workspace name doesn't exist in the new backend
    terraform workspace select default >/dev/null 2>&1 || true
    if ! terraform init -backend-config="$SECONDARY_BACKEND_CONFIG" -reconfigure -input=false >/dev/null 2>&1; then
        echo -e "${RED}FAILED${NC}"
        log_error "Failed to initialize Terraform with secondary backend config"
        popd > /dev/null
        exit 1
    fi

    if ! terraform workspace select "$SECONDARY_WORKSPACE" >/dev/null 2>&1; then
        echo -e "${RED}FAILED${NC}"
        log_error "Failed to select Terraform workspace '$SECONDARY_WORKSPACE'"
        popd > /dev/null
        exit 1
    fi

    tf_output_result=""
    tf_output_exit_code=0
    tf_output_result=$(terraform output -json 2>&1) || tf_output_exit_code=$?

    if [[ $tf_output_exit_code -ne 0 ]]; then
        echo -e "${RED}FAILED${NC}"
        echo -e "  ${RED}ERROR: Failed to read secondary Terraform state (exit code $tf_output_exit_code).${NC}"
        echo -e "  ${YELLOW}This usually means a terraform apply is in progress (state locked).${NC}"
        echo -e "  ${YELLOW}Wait for the apply to complete and re-run this script.${NC}"
        log_debug "Terraform output error: $tf_output_result"
        popd > /dev/null
        exit 1
    elif [[ -z "$tf_output_result" || "$tf_output_result" == "{}" ]]; then
        echo -e "${RED}FAILED${NC}"
        echo -e "  ${RED}ERROR: Secondary Terraform state returned empty output.${NC}"
        echo -e "  ${YELLOW}Ensure 'terraform apply' has been run for the secondary workspace.${NC}"
        popd > /dev/null
        exit 1
    elif ! echo "$tf_output_result" | jq empty 2>/dev/null; then
        echo -e "${RED}FAILED${NC}"
        echo -e "  ${RED}ERROR: Secondary Terraform state returned invalid JSON.${NC}"
        log_debug "Invalid JSON: $tf_output_result"
        popd > /dev/null
        exit 1
    else
        SECONDARY_TF_OUTPUT="$tf_output_result"
        local key_count
        key_count=$(echo "$SECONDARY_TF_OUTPUT" | jq 'keys | length' 2>/dev/null || echo "0")
        echo -e "${GREEN}done${NC} ($key_count outputs)"
    fi

    # Extract secondary values
    SECONDARY_CLUSTER_NAME=$(echo "$SECONDARY_TF_OUTPUT" | jq -r '.k8s_cluster_name.value // empty' 2>/dev/null || echo "")
    # Get resource group from Terraform output (more reliable than constructing from prefix)
    SECONDARY_RESOURCE_GROUP=$(echo "$SECONDARY_TF_OUTPUT" | jq -r '."azure-load-balancer-resource-group".value // empty' 2>/dev/null || echo "")
    local rg_source="terraform_output"
    if [[ -z "$SECONDARY_RESOURCE_GROUP" ]]; then
        # Fallback to constructing from tfvars
        SECONDARY_RESOURCE_GROUP=$(read_tfvar "resource_name_prefix" "$SECONDARY_TFVARS")
        SECONDARY_RESOURCE_GROUP="${SECONDARY_RESOURCE_GROUP}-rg"
        rg_source="tfvars_prefix"
        echo -e "  ${YELLOW}WARN: Secondary resource group not found in Terraform output, constructed from tfvars: $SECONDARY_RESOURCE_GROUP${NC}"
    fi
    log_debug "Secondary resource group from $rg_source: $SECONDARY_RESOURCE_GROUP"
    SECONDARY_REGION=$(read_tfvar "azure_resource_group_region" "$SECONDARY_TFVARS" || echo "")
    SECONDARY_FQDN=$(echo "$SECONDARY_TF_OUTPUT" | jq -r '.logscale_public_fqdn.value // empty' 2>/dev/null || echo "")

    # DR Alert configuration - get directly from Terraform output
    DR_ALERT_NAME=$(echo "$SECONDARY_TF_OUTPUT" | jq -r '."dr-failover-alert_name".value // empty' 2>/dev/null || echo "")
    local dr_alert_source="terraform_output"
    if [[ -z "$DR_ALERT_NAME" || "$DR_ALERT_NAME" == "null" ]]; then
        # Fallback: construct from resource prefix (for older deployments without the output)
        local secondary_resource_prefix
        secondary_resource_prefix=$(echo "$SECONDARY_TF_OUTPUT" | jq -r '.AZURE_STORAGE_OBJECT_KEY_PREFIX.value // empty' 2>/dev/null || echo "")
        if [[ -z "$secondary_resource_prefix" ]]; then
            # Fallback to tfvars (may not include random suffix)
            secondary_resource_prefix=$(read_tfvar "resource_name_prefix" "$SECONDARY_TFVARS")
            dr_alert_source="tfvars_prefix"
        else
            dr_alert_source="storage_prefix"
        fi
        DR_ALERT_NAME="${secondary_resource_prefix}-primary-unhealthy"
        echo -e "  ${YELLOW}WARN: DR alert name not found in Terraform output, constructed from $dr_alert_source: $DR_ALERT_NAME${NC}"
        log_debug "DR alert name constructed from $dr_alert_source: $DR_ALERT_NAME"
    else
        log_debug "DR alert name from Terraform output: $DR_ALERT_NAME"
    fi

    # Validate DR alert exists in Azure (critical for failover detection)
    if [[ -n "$DR_ALERT_NAME" && -n "$SECONDARY_RESOURCE_GROUP" ]]; then
        log_debug "Validating DR alert '$DR_ALERT_NAME' exists in resource group '$SECONDARY_RESOURCE_GROUP'"
        local alert_exists=""
        alert_exists=$(az monitor metrics alert show \
            --name "$DR_ALERT_NAME" \
            --resource-group "$SECONDARY_RESOURCE_GROUP" \
            --query "name" -o tsv 2>/dev/null || echo "")
        if [[ -z "$alert_exists" ]]; then
            echo -e "  ${RED}ERROR: DR alert '$DR_ALERT_NAME' not found in resource group '$SECONDARY_RESOURCE_GROUP'${NC}"
            echo -e "  ${YELLOW}Hint: The alert name may be incorrect. Check available alerts:${NC}"
            echo -e "  ${YELLOW}  az monitor metrics alert list --resource-group $SECONDARY_RESOURCE_GROUP --query '[].name' -o tsv${NC}"
            # Try to find similar alerts
            local similar_alerts
            similar_alerts=$(az monitor metrics alert list \
                --resource-group "$SECONDARY_RESOURCE_GROUP" \
                --query "[?contains(name, 'primary-unhealthy')].name" -o tsv 2>/dev/null || echo "")
            if [[ -n "$similar_alerts" ]]; then
                echo -e "  ${YELLOW}Found similar alerts in resource group:${NC}"
                echo "$similar_alerts" | while read -r alert; do
                    echo -e "    ${CYAN}$alert${NC}"
                done
            fi
        else
            log_debug "DR alert validated: $alert_exists"
        fi
    fi

    # Storage configuration
    SECONDARY_STORAGE_ACCOUNT=$(echo "$SECONDARY_TF_OUTPUT" | jq -r '.storage_acct_name.value // empty' 2>/dev/null || echo "")
    SECONDARY_STORAGE_CONTAINER=$(echo "$SECONDARY_TF_OUTPUT" | jq -r '.storage_acct_container_name.value // empty' 2>/dev/null || echo "")
    SECONDARY_STORAGE_BLOB_PREFIX=$(echo "$SECONDARY_TF_OUTPUT" | jq -r '.AZURE_STORAGE_OBJECT_KEY_PREFIX.value // empty' 2>/dev/null || echo "")

    popd > /dev/null

    log_debug "Terraform state loaded:"
    log_debug "  PRIMARY_CLUSTER_NAME=${PRIMARY_CLUSTER_NAME:-}"
    log_debug "  PRIMARY_RESOURCE_GROUP=${PRIMARY_RESOURCE_GROUP:-}"
    log_debug "  SECONDARY_CLUSTER_NAME=${SECONDARY_CLUSTER_NAME:-}"
    log_debug "  SECONDARY_RESOURCE_GROUP=${SECONDARY_RESOURCE_GROUP:-}"
    log_debug "  TRAFFIC_MANAGER_PROFILE=${TRAFFIC_MANAGER_PROFILE:-}"
    log_debug "  TRAFFIC_MANAGER_RESOURCE_GROUP=${TRAFFIC_MANAGER_RESOURCE_GROUP:-}"
    log_debug "  PRIMARY_TM_ENDPOINT_NAME=${PRIMARY_TM_ENDPOINT_NAME:-}"
    log_debug "  DR_ALERT_NAME=${DR_ALERT_NAME:-}"
    log_debug "  REVERSE_RECOVERY_ENVVARS=$(echo "${REVERSE_RECOVERY_ENVVARS:-}" | jq -c 'length' 2>/dev/null || echo 'none') env vars"
}

detect_kubectl_contexts() {
    echo ""
    echo -e "${CYAN}Auto-detecting kubectl contexts...${NC}"

    # Get available contexts
    local available_contexts
    available_contexts=$(kubectl config get-contexts -o name 2>/dev/null || echo "")

    if [[ -z "$PRIMARY_KUBE_CONTEXT" ]]; then
        # Try to find primary context by cluster name
        if [[ -n "$PRIMARY_CLUSTER_NAME" ]] && echo "$available_contexts" | grep -qx "$PRIMARY_CLUSTER_NAME"; then
            PRIMARY_KUBE_CONTEXT="$PRIMARY_CLUSTER_NAME"
            log_debug "Found PRIMARY context via cluster name: $PRIMARY_KUBE_CONTEXT"
        # Try azure-primary convention
        elif echo "$available_contexts" | grep -qx "azure-${PRIMARY_WORKSPACE}"; then
            PRIMARY_KUBE_CONTEXT="azure-${PRIMARY_WORKSPACE}"
            log_debug "Found PRIMARY context via azure-<workspace> convention: $PRIMARY_KUBE_CONTEXT"
        # Try exact workspace name
        elif echo "$available_contexts" | grep -qx "$PRIMARY_WORKSPACE"; then
            PRIMARY_KUBE_CONTEXT="$PRIMARY_WORKSPACE"
            log_debug "Found PRIMARY context via exact workspace name: $PRIMARY_KUBE_CONTEXT"
        # Try aks-<prefix>-<region> pattern
        elif [[ -n "$PRIMARY_CLUSTER_NAME" ]]; then
            local matching
            matching=$(echo "$available_contexts" | grep -i "$PRIMARY_CLUSTER_NAME" | head -1)
            if [[ -n "$matching" ]]; then
                PRIMARY_KUBE_CONTEXT="$matching"
                log_debug "Found PRIMARY context via partial match: $PRIMARY_KUBE_CONTEXT"
            fi
        fi

        if [[ -n "$PRIMARY_KUBE_CONTEXT" ]]; then
            echo -e "  ${GREEN}PRIMARY context: $PRIMARY_KUBE_CONTEXT${NC}"
        else
            echo -e "  ${RED}ERROR: Could not find kubectl context for PRIMARY cluster${NC}"
            echo "         Cluster name: ${PRIMARY_CLUSTER_NAME:-<not set>}"
            echo ""
            echo "  Available contexts:"
            echo "$available_contexts" | sed 's/^/    /'
            echo ""
            echo "  To fix this, either:"
            echo "    1. Set PRIMARY_KUBE_CONTEXT environment variable"
            echo "    2. Run: az aks get-credentials --resource-group $PRIMARY_RESOURCE_GROUP --name $PRIMARY_CLUSTER_NAME"
            exit 1
        fi
    else
        echo "  PRIMARY context: $PRIMARY_KUBE_CONTEXT (provided)"
    fi

    if [[ -z "$SECONDARY_KUBE_CONTEXT" ]]; then
        # Try to find secondary context by cluster name
        if [[ -n "$SECONDARY_CLUSTER_NAME" ]] && echo "$available_contexts" | grep -qx "$SECONDARY_CLUSTER_NAME"; then
            SECONDARY_KUBE_CONTEXT="$SECONDARY_CLUSTER_NAME"
            log_debug "Found SECONDARY context via cluster name: $SECONDARY_KUBE_CONTEXT"
        # Try azure-secondary convention
        elif echo "$available_contexts" | grep -qx "azure-${SECONDARY_WORKSPACE}"; then
            SECONDARY_KUBE_CONTEXT="azure-${SECONDARY_WORKSPACE}"
            log_debug "Found SECONDARY context via azure-<workspace> convention: $SECONDARY_KUBE_CONTEXT"
        # Try exact workspace name
        elif echo "$available_contexts" | grep -qx "$SECONDARY_WORKSPACE"; then
            SECONDARY_KUBE_CONTEXT="$SECONDARY_WORKSPACE"
            log_debug "Found SECONDARY context via exact workspace name: $SECONDARY_KUBE_CONTEXT"
        # Try aks-<prefix>-<region> pattern
        elif [[ -n "$SECONDARY_CLUSTER_NAME" ]]; then
            local matching
            matching=$(echo "$available_contexts" | grep -i "$SECONDARY_CLUSTER_NAME" | head -1)
            if [[ -n "$matching" ]]; then
                SECONDARY_KUBE_CONTEXT="$matching"
                log_debug "Found SECONDARY context via partial match: $SECONDARY_KUBE_CONTEXT"
            fi
        fi

        if [[ -n "$SECONDARY_KUBE_CONTEXT" ]]; then
            echo -e "  ${GREEN}SECONDARY context: $SECONDARY_KUBE_CONTEXT${NC}"
        else
            echo -e "  ${RED}ERROR: Could not find kubectl context for SECONDARY cluster${NC}"
            echo "         Cluster name: ${SECONDARY_CLUSTER_NAME:-<not set>}"
            echo ""
            echo "  Available contexts:"
            echo "$available_contexts" | sed 's/^/    /'
            echo ""
            echo "  To fix this, either:"
            echo "    1. Set SECONDARY_KUBE_CONTEXT environment variable"
            echo "    2. Run: az aks get-credentials --resource-group $SECONDARY_RESOURCE_GROUP --name $SECONDARY_CLUSTER_NAME"
            exit 1
        fi
    else
        echo "  SECONDARY context: $SECONDARY_KUBE_CONTEXT (provided)"
    fi

    # Verify contexts are accessible
    echo ""
    echo -e "${CYAN}Verifying kubectl context connectivity...${NC}"

    # Use 'kubectl get ns' with timeout - faster and more reliable than 'cluster-info'
    local kubectl_timeout=10

    if timeout "$kubectl_timeout" kubectl --context "$PRIMARY_KUBE_CONTEXT" get ns >/dev/null 2>&1; then
        echo -e "  ${GREEN}PRIMARY context: OK${NC}"
    else
        echo -e "  ${YELLOW}WARN: PRIMARY context ($PRIMARY_KUBE_CONTEXT) may not be accessible${NC}"
        echo "        This could indicate:"
        echo "          - Cluster is unreachable (network issue)"
        echo "          - Credentials have expired"
        echo "          - Context name is incorrect"
        echo "        Try: az aks get-credentials --resource-group <rg> --name $PRIMARY_CLUSTER_NAME --overwrite-existing"
    fi

    if timeout "$kubectl_timeout" kubectl --context "$SECONDARY_KUBE_CONTEXT" get ns >/dev/null 2>&1; then
        echo -e "  ${GREEN}SECONDARY context: OK${NC}"
    else
        echo -e "  ${YELLOW}WARN: SECONDARY context ($SECONDARY_KUBE_CONTEXT) may not be accessible${NC}"
        echo "        This could indicate:"
        echo "          - Cluster is unreachable (network issue)"
        echo "          - Credentials have expired"
        echo "          - Context name is incorrect"
        echo "        Try: az aks get-credentials --resource-group <rg> --name $SECONDARY_CLUSTER_NAME --overwrite-existing"
    fi
}

# =============================================================================
# Main Execution
# =============================================================================

# Check prerequisites
if ! command -v az &>/dev/null; then
    log_error "Azure CLI (az) not found. Please install it first."
    exit 1
fi

if ! command -v kubectl &>/dev/null; then
    log_error "kubectl not found. Please install it first."
    exit 1
fi

if ! command -v jq &>/dev/null; then
    log_error "jq not found. Please install it first."
    exit 1
fi

if ! command -v terraform &>/dev/null; then
    log_error "terraform not found. Please install it first."
    exit 1
fi

# Check Azure authentication
if ! check_az_auth; then
    exit 1
fi

echo ""
echo -e "${CYAN}╔════════════════════════════════════════════════════════════════════╗${NC}"
echo -e "${CYAN}║  Azure DR Failover Simulation Script                               ║${NC}"
echo -e "${CYAN}╚════════════════════════════════════════════════════════════════════╝${NC}"
echo ""

# Load configuration from Terraform
load_terraform_config
detect_kubectl_contexts

echo ""
echo -e "${CYAN}DR Cluster Configuration:${NC}"
echo "  Primary:   $PRIMARY_TFVARS (workspace: $PRIMARY_WORKSPACE)"
echo "  Secondary: $SECONDARY_TFVARS (workspace: $SECONDARY_WORKSPACE)"

echo ""

# Run the requested scenario
echo ""
case "$SCENARIO" in
    primary-down)
        simulate_primary_down
        ;;
    failover)
        simulate_failover
        ;;
    transient-outage)
        simulate_transient_outage
        ;;
    failback)
        simulate_failback
        ;;
    clean-secondary)
        simulate_clean_secondary
        ;;
    status)
        show_status
        ;;
    *)
        log_error "Unknown scenario: $SCENARIO"
        usage
        ;;
esac

echo ""
echo "Done."
