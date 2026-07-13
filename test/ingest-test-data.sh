#!/usr/bin/env bash
# Ingest test data into a LogScale cluster for DR verification.
#
# Usage:
#   ./test/ingest-test-data.sh <kube-context> <repo-name> [event-count] [namespace]
#
# Example:
#   ./test/ingest-test-data.sh aks-zx0rz2-drsec dr-failover-test-8 50 log

set -euo pipefail

KUBE_CONTEXT="${1:?Usage: $0 <kube-context> <repo-name> [event-count] [namespace]}"
REPO_NAME="${2:?Usage: $0 <kube-context> <repo-name> [event-count] [namespace]}"
EVENT_COUNT="${3:-50}"
NAMESPACE="${4:-log}"

LOCAL_PORT=19099

# Find the HumioCluster name (used for service and secret names)
CLUSTER_NAME=$(kubectl --context "$KUBE_CONTEXT" -n "$NAMESPACE" get humiocluster -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)
if [[ -z "$CLUSTER_NAME" ]]; then
    echo "ERROR: No HumioCluster found in namespace $NAMESPACE on context $KUBE_CONTEXT"
    exit 1
fi

# Get admin token
ADMIN_TOKEN=$(kubectl --context "$KUBE_CONTEXT" -n "$NAMESPACE" get secret "${CLUSTER_NAME}-admin-token" -o jsonpath='{.data.token}' | base64 -d)
if [[ -z "$ADMIN_TOKEN" ]]; then
    echo "ERROR: Could not get admin token from secret ${CLUSTER_NAME}-admin-token"
    exit 1
fi

# Set up port-forward
pkill -f "port-forward.*${LOCAL_PORT}" 2>/dev/null || true
sleep 1
kubectl --context "$KUBE_CONTEXT" -n "$NAMESPACE" port-forward "svc/${CLUSTER_NAME}" "${LOCAL_PORT}:8080" &>/dev/null &
PF_PID=$!
trap "kill $PF_PID 2>/dev/null || true" EXIT
sleep 4

BASE_URL="https://127.0.0.1:${LOCAL_PORT}"

# Verify connectivity
STATUS=$(curl -sk -o /dev/null -w "%{http_code}" "${BASE_URL}/api/v1/status" 2>/dev/null)
if [[ "$STATUS" != "200" ]]; then
    echo "ERROR: Cannot reach LogScale at ${BASE_URL} (HTTP ${STATUS})"
    exit 1
fi
echo "Connected to LogScale on ${KUBE_CONTEXT} (${CLUSTER_NAME})"

# Create repo via GraphQL (idempotent — returns existing repo if already exists)
CREATE_RESULT=$(curl -sk -H "Authorization: Bearer $ADMIN_TOKEN" \
    -H "Content-Type: application/json" \
    -d "{\"query\":\"mutation { createRepository(name: \\\"${REPO_NAME}\\\") { repository { name } } }\"}" \
    "${BASE_URL}/graphql" 2>/dev/null)

if echo "$CREATE_RESULT" | python3 -c "import json,sys; d=json.load(sys.stdin); print(d['data']['createRepository']['repository']['name'])" &>/dev/null; then
    echo "Repo ready: ${REPO_NAME}"
elif echo "$CREATE_RESULT" | grep -qi "already taken\|already exists"; then
    echo "Repo already exists: ${REPO_NAME}"
else
    echo "WARN: Repo create result: ${CREATE_RESULT}"
    exit 1
fi

# Get ingest token via GraphQL
INGEST_TOKEN=$(curl -sk -H "Authorization: Bearer $ADMIN_TOKEN" \
    -H "Content-Type: application/json" \
    -d "{\"query\":\"{ repository(name: \\\"${REPO_NAME}\\\") { ingestTokens { token } } }\"}" \
    "${BASE_URL}/graphql" \
    | python3 -c "import json,sys; d=json.load(sys.stdin); print(d['data']['repository']['ingestTokens'][0]['token'])" 2>/dev/null) || true

if [[ -z "$INGEST_TOKEN" ]]; then
    echo "ERROR: Could not get ingest token for repo ${REPO_NAME}"
    exit 1
fi

# Build messages array for humio-unstructured ingest (each message = 1 event)
EVENTS_FILE=$(mktemp)
trap "kill $PF_PID 2>/dev/null || true; rm -f $EVENTS_FILE" EXIT

python3 -c "
import json
messages = ['${REPO_NAME} event ' + str(i) for i in range(1, ${EVENT_COUNT} + 1)]
print(json.dumps([{'fields': {'source': 'dr-test', 'repo': '${REPO_NAME}'}, 'messages': messages}]))
" > "$EVENTS_FILE"

# Ingest via humio-unstructured API
INGEST_CODE=$(curl -sk -o /dev/null -w "%{http_code}" -X POST \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $INGEST_TOKEN" \
    --data-binary "@${EVENTS_FILE}" \
    "${BASE_URL}/api/v1/ingest/humio-unstructured")

if [[ "$INGEST_CODE" == "200" ]]; then
    echo "Ingested ${EVENT_COUNT} events into ${REPO_NAME}"
else
    echo "ERROR: Ingest returned HTTP ${INGEST_CODE}"
    exit 1
fi

# Wait for indexing and verify
sleep 5
RESULT=$(curl -sk -H "Authorization: Bearer $ADMIN_TOKEN" \
    -H "Content-Type: application/json" \
    -d '{"queryString":"count()","start":"1d","isLive":false}' \
    "${BASE_URL}/api/v1/repositories/${REPO_NAME}/query")

echo "Verification: ${RESULT}"
