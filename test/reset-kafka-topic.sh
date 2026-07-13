#!/usr/bin/env bash
# =============================================================================
# Reset a Kafka topic managed by Strimzi on Kubernetes
# =============================================================================
#
# Deletes and lets Kafka/LogScale recreate a topic. Required during DR reverse
# recovery to avoid "FATAL: The Kafka epoch key has changed" or
# OffsetOutOfRangeException when loading a snapshot from a different cluster.
#
# Why a separate pod?
#   Strimzi Kafka uses TLS on port 9093 (plaintext 9092 is not available).
#   Running kafka-topics.sh inside the Kafka container causes OOM because the
#   2 GB cgroup limit cannot support a second JVM. This script spawns a
#   lightweight temporary pod with its own memory limit and the cluster CA cert.
#
# Usage:
#   ./reset-kafka-topic.sh [options]
#
# Options:
#   --context <ctx>       kubectl context (default: current context)
#   --namespace <ns>      Kubernetes namespace (default: logging)
#   --topic <name>        Topic to delete (default: global-events)
#   --help                Show this help message
#
# Examples:
#   ./reset-kafka-topic.sh --context aks-primary
#   ./reset-kafka-topic.sh --context aks-secondary --topic global-events
#   ./reset-kafka-topic.sh --namespace my-logscale --context aks-primary
#
# =============================================================================

set -euo pipefail

# Defaults
CONTEXT=""
NAMESPACE="logging"
TOPIC="global-events"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

usage() {
    sed -n '/^# Usage:/,/^# =====/p' "$0" | grep -v '# =====' | sed 's/^# //'
    exit 0
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --context)    CONTEXT="$2"; shift 2 ;;
        --namespace)  NAMESPACE="$2"; shift 2 ;;
        --topic)      TOPIC="$2"; shift 2 ;;
        --help|-h)    usage ;;
        *)            echo "Unknown option: $1"; usage ;;
    esac
done

# Build kubectl prefix
KUBECTL="kubectl"
if [[ -n "$CONTEXT" ]]; then
    KUBECTL="kubectl --context $CONTEXT"
fi

echo "Resetting Kafka topic '$TOPIC' in namespace '$NAMESPACE'"
[[ -n "$CONTEXT" ]] && echo "  Context: $CONTEXT"

# --- Find a running Kafka pod ---
KAFKA_LABEL="strimzi.io/kind=Kafka,strimzi.io/component-type=kafka"
KAFKA_POD=$($KUBECTL -n "$NAMESPACE" get pods -l "$KAFKA_LABEL" \
    --field-selector=status.phase=Running \
    -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)

if [[ -z "$KAFKA_POD" ]]; then
    echo -e "${RED}ERROR: No running Kafka pod found in namespace '$NAMESPACE'.${NC}"
    exit 1
fi
echo "  Kafka pod: $KAFKA_POD"

# --- Get cluster name and image ---
KAFKA_CLUSTER=$($KUBECTL -n "$NAMESPACE" get pod "$KAFKA_POD" \
    -o jsonpath='{.metadata.labels.strimzi\.io/cluster}' 2>/dev/null)
KAFKA_IMAGE=$($KUBECTL -n "$NAMESPACE" get pod "$KAFKA_POD" \
    -o jsonpath='{.spec.containers[0].image}' 2>/dev/null)

if [[ -z "$KAFKA_CLUSTER" ]]; then
    echo -e "${RED}ERROR: Could not determine Kafka cluster name from pod labels.${NC}"
    exit 1
fi
echo "  Kafka cluster: $KAFKA_CLUSTER"

BOOTSTRAP="${KAFKA_CLUSTER}-kafka-bootstrap.${NAMESPACE}.svc.cluster.local:9093"

# --- Check if topic exists (filesystem check, no extra JVM) ---
TOPIC_DIRS=$($KUBECTL -n "$NAMESPACE" exec "$KAFKA_POD" -c kafka -- \
    find /var/lib/kafka/data-0/kafka-log0/ -maxdepth 1 -type d -name "${TOPIC}-*" \
    2>/dev/null | wc -l | tr -d '[:space:]')

if [[ "${TOPIC_DIRS:-0}" -eq 0 ]]; then
    echo -e "${GREEN}Topic '$TOPIC' does not exist. Nothing to do.${NC}"
    exit 0
fi

echo "  Topic '$TOPIC' exists ($TOPIC_DIRS partition dir(s)). Deleting..."

# --- Spawn temporary admin pod ---
CA_SECRET="${KAFKA_CLUSTER}-cluster-ca-cert"
ADMIN_POD="kafka-topic-admin-$$"

echo "  Spawning temporary admin pod '$ADMIN_POD'..."

$KUBECTL -n "$NAMESPACE" run "$ADMIN_POD" \
    --rm -i --restart=Never \
    --image="$KAFKA_IMAGE" \
    --overrides="{
        \"spec\": {
            \"nodeSelector\": {\"k8s-app\": \"logscale-digest\"},
            \"tolerations\": [{\"operator\": \"Exists\"}],
            \"volumes\": [{\"name\": \"ca\", \"secret\": {\"secretName\": \"$CA_SECRET\"}}],
            \"containers\": [{
                \"name\": \"admin\",
                \"image\": \"$KAFKA_IMAGE\",
                \"command\": [\"bash\", \"-c\", \"keytool -import -trustcacerts -alias ca -file /certs/ca.crt -keystore /tmp/ts.p12 -storetype PKCS12 -storepass changeit -noprompt 2>/dev/null && printf 'security.protocol=SSL\nssl.truststore.location=/tmp/ts.p12\nssl.truststore.password=changeit\nssl.truststore.type=PKCS12\n' > /tmp/client.properties && /opt/kafka/bin/kafka-topics.sh --bootstrap-server $BOOTSTRAP --command-config /tmp/client.properties --delete --topic $TOPIC --if-exists 2>&1; echo EXIT_CODE=\\$?\"],
                \"resources\": {\"limits\": {\"memory\": \"512Mi\"}, \"requests\": {\"memory\": \"256Mi\"}},
                \"volumeMounts\": [{\"name\": \"ca\", \"mountPath\": \"/certs\", \"readOnly\": true}]
            }]
        }
    }" 2>&1 | tee /dev/stderr | grep -q "EXIT_CODE=0" && {
    echo -e "${GREEN}Topic '$TOPIC' deleted successfully.${NC}"
    exit 0
} || true

# --- Fallback: verify via filesystem ---
TOPIC_DIRS_AFTER=$($KUBECTL -n "$NAMESPACE" exec "$KAFKA_POD" -c kafka -- \
    find /var/lib/kafka/data-0/kafka-log0/ -maxdepth 1 -type d -name "${TOPIC}-*" \
    2>/dev/null | grep -v "\-delete$" | wc -l | tr -d '[:space:]')

if [[ "${TOPIC_DIRS_AFTER:-0}" -eq 0 ]]; then
    echo -e "${GREEN}Topic '$TOPIC' deleted (verified via filesystem).${NC}"
    exit 0
fi

echo -e "${RED}ERROR: Failed to delete topic '$TOPIC'. Manual intervention required.${NC}"
exit 1
