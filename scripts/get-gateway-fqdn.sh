#!/usr/bin/env bash
# Reads the AGC Gateway FQDN from Kubernetes Gateway status.
# Returns "" immediately if the Gateway does not exist yet (early targeted applies).
# Args: <kubeconfig_path> <namespace> <gateway_name>
# Returns JSON: {"fqdn": "<value>"} or {"fqdn": ""} if not found.

KUBECONFIG_PATH="$1"
NAMESPACE="$2"
GATEWAY_NAME="$3"

FQDN=$(KUBECONFIG="$KUBECONFIG_PATH" kubectl get gateway -n "$NAMESPACE" "$GATEWAY_NAME" \
  -o jsonpath='{.status.addresses[0].value}' 2>/dev/null) || FQDN=""

printf '{"fqdn":"%s"}\n' "$FQDN"
