"""
DR Failover Function for LogScale Azure
This Azure Function scales the humio-operator deployment from 0 to 1
when the primary cluster becomes unhealthy, triggering DR failover.

Trigger mechanism:
- HTTP Trigger: Called by Azure Monitor Alert Action Group when the
  primary Traffic Manager endpoint becomes unhealthy.

Features:
- Lazy loading of heavy dependencies to reduce cold start time
- Caching of Azure credentials and Kubernetes clients between invocations
- Exponential backoff retry logic with jitter for transient failures
- Retry statistics tracking for observability
- TLS secret cleanup to prevent CA certificate mismatch
- Secondary cluster health validation before failover
- Health check endpoint for monitoring
- Pre-failover holdoff to prevent flapping (PRE_FAILOVER_FAILURE_SECONDS)
- Disables primary Traffic Manager endpoint after failover to prevent automatic failback
"""

import os
import time
import logging
import json
import random
from datetime import datetime, timezone
from dataclasses import dataclass, field
from functools import wraps
from typing import Callable

# Only import azure.functions at module level (lightweight)
import azure.functions as func

app = func.FunctionApp()

# Configure logging
logging.basicConfig(level=logging.INFO)
logger = logging.getLogger(__name__)

# =============================================================================
# Configuration from Environment Variables
# =============================================================================

AKS_CLUSTER_NAME = os.environ.get("AKS_CLUSTER_NAME")
AKS_RESOURCE_GROUP = os.environ.get("AKS_RESOURCE_GROUP")
OPERATOR_NAMESPACE = os.environ.get("OPERATOR_NAMESPACE", "logging")
PRE_FAILOVER_FAILURE_SECONDS = int(os.environ.get("PRE_FAILOVER_FAILURE_SECONDS", "180"))
COOLDOWN_SECONDS = int(os.environ.get("COOLDOWN_SECONDS", "300"))
HUMIOCLUSTER_NAME = os.environ.get("HUMIOCLUSTER_NAME", "")

# Traffic Manager context (optional but strongly recommended)
TM_PROFILE_NAME = os.environ.get("TM_PROFILE_NAME")
TM_RESOURCE_GROUP = os.environ.get("TM_RESOURCE_GROUP")
TM_ENDPOINT_NAME = os.environ.get("TM_ENDPOINT_NAME")

# Retry configuration (with sensible defaults)
MAX_RETRIES = int(os.environ.get("MAX_RETRIES", "3"))
BASE_DELAY_SECONDS = float(os.environ.get("BASE_DELAY_SECONDS", "1.0"))
MAX_DELAY_SECONDS = float(os.environ.get("MAX_DELAY_SECONDS", "30.0"))

# Annotations for tracking
FAILOVER_ANNOTATION = "logscale.dr/last-failover-epoch"
DEGRADED_SINCE_ANNOTATION = "logscale.dr/degraded-since-epoch"

# HTTP status codes that indicate transient failures and should trigger retry
RETRYABLE_STATUS_CODES = frozenset([429, 500, 502, 503, 504])

# =============================================================================
# CACHED CLIENTS - Persist across warm invocations to reduce latency
# =============================================================================
_cached_credential = None
_cached_k8s_client = None
_cached_k8s_config_time = 0
_K8S_CONFIG_TTL = 300  # Refresh K8s config every 5 minutes


# =============================================================================
# Retry Statistics Tracking
# =============================================================================

@dataclass
class RetryStats:
    """Track retry statistics for observability and debugging."""
    total_attempts: int = 0
    successful_retries: int = 0
    failed_operations: int = 0
    total_delay_seconds: float = 0.0
    errors_by_status: dict = field(default_factory=dict)
    errors_by_type: dict = field(default_factory=dict)


# Global retry stats for the current function invocation
retry_stats = RetryStats()


def _reset_retry_stats():
    """Reset retry statistics for a new invocation."""
    global retry_stats
    retry_stats = RetryStats()


def _get_retry_stats_dict() -> dict:
    """Convert retry stats to a dictionary for logging/response."""
    return {
        "total_attempts": retry_stats.total_attempts,
        "successful_retries": retry_stats.successful_retries,
        "failed_operations": retry_stats.failed_operations,
        "total_delay_seconds": round(retry_stats.total_delay_seconds, 2),
        "errors_by_status": retry_stats.errors_by_status,
        "errors_by_type": retry_stats.errors_by_type,
    }


# =============================================================================
# Retry Logic Implementation
# =============================================================================

def _calculate_delay(attempt: int, base_delay: float, max_delay: float, exponential_base: float = 2.0) -> float:
    """
    Calculate delay with exponential backoff and jitter.

    Args:
        attempt: Current attempt number (0-indexed)
        base_delay: Base delay in seconds
        max_delay: Maximum delay cap in seconds
        exponential_base: Base for exponential calculation (default 2.0)

    Returns:
        Delay in seconds with jitter applied

    Example delays (base=1.0, max=30.0):
        attempt 0: ~1.0s (+-0.25s jitter)
        attempt 1: ~2.0s (+-0.5s jitter)
        attempt 2: ~4.0s (+-1.0s jitter)
        attempt 3: ~8.0s (+-2.0s jitter)
    """
    # Calculate exponential backoff
    delay = min(base_delay * (exponential_base ** attempt), max_delay)

    # Add jitter (+-25%) to prevent thundering herd problem
    jitter = delay * 0.25 * (2 * random.random() - 1)

    return max(0.1, delay + jitter)


def retry_with_backoff(
    max_retries: int = MAX_RETRIES,
    base_delay: float = BASE_DELAY_SECONDS,
    max_delay: float = MAX_DELAY_SECONDS,
    operation_name: str = "operation",
):
    """
    Decorator that retries a function with exponential backoff and jitter.

    Retries are triggered for:
    - HTTP 429 (Too Many Requests) - Kubernetes API rate limiting
    - HTTP 500 (Internal Server Error) - Transient server errors
    - HTTP 502 (Bad Gateway) - Load balancer/proxy issues
    - HTTP 503 (Service Unavailable) - API server overloaded
    - HTTP 504 (Gateway Timeout) - Request timeout
    - Connection errors (ConnectionError, ConnectionResetError, TimeoutError, OSError)

    Non-retryable errors (fail immediately):
    - HTTP 400 (Bad Request) - Invalid request
    - HTTP 401 (Unauthorized) - Authentication failed
    - HTTP 403 (Forbidden) - Permission denied
    - HTTP 404 (Not Found) - Resource doesn't exist
    - HTTP 409 (Conflict) - Resource version conflict
    - HTTP 422 (Unprocessable Entity) - Validation error

    Args:
        max_retries: Maximum number of retry attempts
        base_delay: Initial delay in seconds before first retry
        max_delay: Maximum delay cap between retries
        operation_name: Human-readable name for logging
    """
    def decorator(func: Callable):
        @wraps(func)
        def wrapper(*args, **kwargs):
            # Lazy import to reduce cold start
            from kubernetes.client.rest import ApiException

            global retry_stats
            last_exception = None

            for attempt in range(max_retries + 1):
                retry_stats.total_attempts += 1

                try:
                    result = func(*args, **kwargs)

                    # Log successful retry
                    if attempt > 0:
                        retry_stats.successful_retries += 1
                        logger.info(
                            f"[{operation_name}] Succeeded after {attempt} retry attempt(s)"
                        )

                    return result

                except ApiException as e:
                    last_exception = e
                    status_key = f"http_{e.status}"
                    retry_stats.errors_by_status[status_key] = retry_stats.errors_by_status.get(status_key, 0) + 1

                    # Check if this is a retryable status code
                    if e.status not in RETRYABLE_STATUS_CODES:
                        logger.error(
                            f"[{operation_name}] Non-retryable API error (HTTP {e.status}): {e.reason}"
                        )
                        retry_stats.failed_operations += 1
                        raise

                    # Check if we have retries remaining
                    if attempt >= max_retries:
                        logger.error(
                            f"[{operation_name}] Max retries ({max_retries}) exhausted. "
                            f"Last error (HTTP {e.status}): {e.reason}"
                        )
                        retry_stats.failed_operations += 1
                        raise

                    # Calculate and apply delay
                    delay = _calculate_delay(attempt, base_delay, max_delay)
                    retry_stats.total_delay_seconds += delay

                    logger.warning(
                        f"[{operation_name}] Retryable API error (HTTP {e.status}): {e.reason}. "
                        f"Attempt {attempt + 1}/{max_retries + 1}, retrying in {delay:.2f}s..."
                    )
                    time.sleep(delay)

                except (ConnectionError, ConnectionResetError, TimeoutError, OSError) as e:
                    last_exception = e
                    error_type = type(e).__name__
                    retry_stats.errors_by_type[error_type] = retry_stats.errors_by_type.get(error_type, 0) + 1

                    # Check if we have retries remaining
                    if attempt >= max_retries:
                        logger.error(
                            f"[{operation_name}] Max retries ({max_retries}) exhausted. "
                            f"Last connection error: {e}"
                        )
                        retry_stats.failed_operations += 1
                        raise

                    # Calculate and apply delay
                    delay = _calculate_delay(attempt, base_delay, max_delay)
                    retry_stats.total_delay_seconds += delay

                    logger.warning(
                        f"[{operation_name}] Connection error: {e}. "
                        f"Attempt {attempt + 1}/{max_retries + 1}, retrying in {delay:.2f}s..."
                    )
                    time.sleep(delay)

            # Should not reach here, but handle edge case
            if last_exception:
                raise last_exception

        return wrapper
    return decorator


# =============================================================================
# Azure Credential and Client Functions
# =============================================================================

def _get_azure_credential():
    """
    Get or create cached Azure credential.
    Lazy loads azure.identity to reduce cold start time.
    """
    global _cached_credential
    if _cached_credential is None:
        logger.info("Creating new DefaultAzureCredential (first invocation)")
        from azure.identity import DefaultAzureCredential
        _cached_credential = DefaultAzureCredential()
    return _cached_credential


def get_subscription_id():
    """Get Azure subscription ID from environment or Instance Metadata Service."""
    subscription_id = os.environ.get("AZURE_SUBSCRIPTION_ID")

    if not subscription_id:
        try:
            import requests
            response = requests.get(
                "http://169.254.169.254/metadata/instance/compute/subscriptionId",
                headers={"Metadata": "true"},
                params={"api-version": "2021-02-01"},
                timeout=5
            )
            subscription_id = response.text
        except Exception as e:
            logger.error(f"Failed to get subscription ID from IMDS: {e}")
            raise

    return subscription_id


@retry_with_backoff(operation_name="get_aks_credentials")
def get_aks_credentials():
    """
    Get AKS cluster credentials using Azure DefaultAzureCredential.
    Returns the kubeconfig as a string.
    Lazy loads Azure SDK to reduce cold start time.
    """
    logger.info("Getting AKS credentials...")
    from azure.mgmt.containerservice import ContainerServiceClient

    credential = _get_azure_credential()
    subscription_id = get_subscription_id()

    container_client = ContainerServiceClient(credential, subscription_id)

    # Get admin credentials for the AKS cluster
    credentials = container_client.managed_clusters.list_cluster_admin_credentials(
        resource_group_name=AKS_RESOURCE_GROUP,
        resource_name=AKS_CLUSTER_NAME
    )

    # Parse kubeconfig from response
    kubeconfig_bytes = credentials.kubeconfigs[0].value
    kubeconfig = kubeconfig_bytes.decode("utf-8")

    logger.info(f"Retrieved kubeconfig ({len(kubeconfig)} bytes)")
    return kubeconfig


def configure_k8s_client(kubeconfig_str: str):
    """
    Configure the Kubernetes client from kubeconfig string.
    Lazy loads kubernetes module to reduce cold start time.

    Sets explicit connection and read timeouts to prevent hanging when
    the AKS API server is unreachable due to network issues or IP restrictions.
    """
    import tempfile
    from kubernetes import config, client

    logger.info("Configuring Kubernetes client...")

    # Write kubeconfig to temp file
    with tempfile.NamedTemporaryFile(mode='w', suffix='.yaml', delete=False) as f:
        f.write(kubeconfig_str)
        kubeconfig_path = f.name

    try:
        # Load config from file
        config.load_kube_config(config_file=kubeconfig_path)

        # Configure explicit timeouts to prevent hanging on network issues
        # This is critical for Azure Functions where the gateway times out at 240s
        configuration = client.Configuration.get_default_copy()
        # Connect timeout (seconds) - how long to wait to establish connection
        configuration.connect_timeout = 10
        # Read timeout (seconds) - how long to wait for response after connecting
        configuration.read_timeout = 30
        # Disable SSL verification warnings for cleaner logs (cert is still verified)
        configuration.verify_ssl = True
        # Apply the configuration
        client.Configuration.set_default(configuration)

        logger.info("Kubernetes client configured successfully (connect_timeout=10s, read_timeout=30s)")
    finally:
        # Clean up temp file
        os.unlink(kubeconfig_path)


def get_k8s_apps_client():
    """
    Get or create cached Kubernetes AppsV1Api client.
    Refreshes credentials if TTL expired.
    """
    global _cached_k8s_client, _cached_k8s_config_time
    from kubernetes import client

    now = time.time()

    # Check if we need to refresh the client
    if _cached_k8s_client is None or (now - _cached_k8s_config_time) > _K8S_CONFIG_TTL:
        logger.info("Initializing/refreshing Kubernetes client...")
        kubeconfig = get_aks_credentials()
        configure_k8s_client(kubeconfig)
        _cached_k8s_client = client.AppsV1Api()
        _cached_k8s_config_time = now
        logger.info("Kubernetes client ready")
    else:
        logger.info("Using cached Kubernetes client")

    return _cached_k8s_client


def get_k8s_core_client():
    """Get Kubernetes CoreV1Api client (for secret operations)."""
    from kubernetes import client
    # Ensure K8s config is loaded
    get_k8s_apps_client()
    return client.CoreV1Api()


# =============================================================================
# Secondary Cluster Health Check
# =============================================================================

@retry_with_backoff(operation_name="check_aks_cluster_health")
def check_aks_cluster_health() -> bool:
    """
    Check if the secondary AKS cluster is healthy before attempting failover.

    Returns:
        True if cluster is healthy (Running), False otherwise
    """
    from azure.mgmt.containerservice import ContainerServiceClient

    credential = _get_azure_credential()
    subscription_id = get_subscription_id()

    container_client = ContainerServiceClient(credential, subscription_id)

    cluster = container_client.managed_clusters.get(
        resource_group_name=AKS_RESOURCE_GROUP,
        resource_name=AKS_CLUSTER_NAME
    )

    # Check provisioning state
    if cluster.provisioning_state == "Succeeded" and cluster.power_state.code == "Running":
        logger.info(f"Secondary cluster {AKS_CLUSTER_NAME} is healthy (Running)")
        return True
    else:
        logger.error(
            f"Secondary cluster {AKS_CLUSTER_NAME} status: "
            f"provisioning={cluster.provisioning_state}, power={cluster.power_state.code}"
        )
        return False


# =============================================================================
# Traffic Manager Health Check
# =============================================================================

@retry_with_backoff(operation_name="get_traffic_manager_status")
def get_traffic_manager_endpoint_status() -> tuple:
    """
    Get the current status of the Traffic Manager endpoint.
    Returns (endpoint_status, monitor_status) tuple.
    Lazy loads Azure SDK to reduce cold start time.
    """
    if not all([TM_PROFILE_NAME, TM_RESOURCE_GROUP, TM_ENDPOINT_NAME]):
        logger.warning("Traffic Manager configuration incomplete, cannot poll status")
        return None, None

    from azure.mgmt.trafficmanager import TrafficManagerManagementClient

    credential = _get_azure_credential()
    subscription_id = get_subscription_id()

    tm_client = TrafficManagerManagementClient(credential, subscription_id)

    endpoint = tm_client.endpoints.get(
        resource_group_name=TM_RESOURCE_GROUP,
        profile_name=TM_PROFILE_NAME,
        endpoint_type="ExternalEndpoints",
        endpoint_name=TM_ENDPOINT_NAME
    )

    return endpoint.endpoint_status, endpoint.endpoint_monitor_status


@retry_with_backoff(operation_name="disable_primary_tm_endpoint")
def disable_primary_tm_endpoint() -> bool:
    """
    Disable the primary Traffic Manager endpoint to prevent automatic failback.

    After DR failover, if the primary recovers health probes, Traffic Manager
    would automatically route traffic back to priority-1. Disabling the endpoint
    ensures traffic stays on the secondary until an operator explicitly re-enables
    the primary during a controlled failback procedure.
    """
    if not all([TM_PROFILE_NAME, TM_RESOURCE_GROUP, TM_ENDPOINT_NAME]):
        logger.warning("Traffic Manager configuration incomplete, cannot disable endpoint")
        return False

    from azure.mgmt.trafficmanager import TrafficManagerManagementClient

    credential = _get_azure_credential()
    subscription_id = get_subscription_id()

    tm_client = TrafficManagerManagementClient(credential, subscription_id)

    # Get current endpoint to preserve all properties (target, priority, etc.)
    current = tm_client.endpoints.get(
        resource_group_name=TM_RESOURCE_GROUP,
        profile_name=TM_PROFILE_NAME,
        endpoint_type="ExternalEndpoints",
        endpoint_name=TM_ENDPOINT_NAME,
    )

    # Update only the endpoint status to Disabled
    current.endpoint_status = "Disabled"

    tm_client.endpoints.update(
        resource_group_name=TM_RESOURCE_GROUP,
        profile_name=TM_PROFILE_NAME,
        endpoint_type="ExternalEndpoints",
        endpoint_name=TM_ENDPOINT_NAME,
        parameters=current,
    )

    logger.info(
        "FAILOVER - Disabled primary Traffic Manager endpoint '%s' to prevent automatic failback",
        TM_ENDPOINT_NAME,
    )
    return True


# =============================================================================
# TLS Secret Cleanup
# =============================================================================

@retry_with_backoff(operation_name="cleanup_tls_secret")
def cleanup_stale_tls_secret(core_v1, namespace: str, humiocluster_name: str) -> bool:
    """
    Delete stale TLS secret before scaling operator to prevent CA certificate mismatch.

    In DR standby deployments, when the operator is scaled to 0 and later scaled back up,
    the CA keypair may be regenerated but the cluster TLS secret ({humiocluster_name})
    retains the old CA. This causes TLS verification failures when the operator tries
    to communicate with LogScale pods.

    Deleting the TLS secret allows cert-manager to recreate it with the correct CA
    from the current CA keypair.

    See: humio-operator/internal/helpers/clusterinterface.go line 213

    Retryable errors: 429, 500, 502, 503, 504, connection errors
    Non-retryable: 404 is handled gracefully (secret doesn't exist)
    """
    from kubernetes.client.rest import ApiException

    if not humiocluster_name:
        logger.info("HUMIOCLUSTER_NAME not set; skipping TLS secret cleanup")
        return True

    secret_name = humiocluster_name

    try:
        core_v1.read_namespaced_secret(name=secret_name, namespace=namespace)
        logger.info(f"Found TLS secret '{secret_name}' in namespace '{namespace}'")

        core_v1.delete_namespaced_secret(name=secret_name, namespace=namespace)
        logger.info(f"Deleted stale TLS secret '{secret_name}' to prevent CA mismatch")
        logger.info("  cert-manager will recreate the secret with the current CA")
        return True

    except ApiException as e:
        if e.status == 404:
            logger.info(f"TLS secret '{secret_name}' not found; nothing to cleanup")
            return True
        # Re-raise for retry logic to handle
        raise


# =============================================================================
# Kubernetes Operations with Retry
# =============================================================================

@retry_with_backoff(operation_name="check_cooldown")
def check_cooldown(apps_v1) -> bool:
    """
    Check if we're still in cooldown period from a previous failover.
    Returns True if cooldown is active (should NOT failover).
    """
    from kubernetes.client.rest import ApiException

    try:
        deployment = apps_v1.read_namespaced_deployment(
            name="humio-operator",
            namespace=OPERATOR_NAMESPACE
        )

        annotations = deployment.metadata.annotations or {}
        last_failover = annotations.get(FAILOVER_ANNOTATION)

        if last_failover:
            last_failover_time = int(last_failover)
            elapsed = int(time.time()) - last_failover_time

            if elapsed < COOLDOWN_SECONDS:
                logger.info(f"Cooldown active: {COOLDOWN_SECONDS - elapsed}s remaining")
                return True
    except ApiException as e:
        if e.status == 404:
            logger.info("humio-operator deployment not found, no cooldown check needed")
        else:
            raise

    return False


@retry_with_backoff(operation_name="get_degraded_since")
def get_degraded_since(apps_v1) -> int:
    """
    Get the timestamp when endpoint first became degraded.
    Returns 0 if not tracking degraded state.
    """
    from kubernetes.client.rest import ApiException

    try:
        deployment = apps_v1.read_namespaced_deployment(
            name="humio-operator",
            namespace=OPERATOR_NAMESPACE
        )

        annotations = deployment.metadata.annotations or {}
        degraded_since = annotations.get(DEGRADED_SINCE_ANNOTATION)

        if degraded_since:
            return int(degraded_since)
    except ApiException as e:
        if e.status != 404:
            raise

    return 0


@retry_with_backoff(operation_name="set_degraded_since")
def set_degraded_since(apps_v1, timestamp: int):
    """
    Set or clear the degraded_since annotation on the humio-operator deployment.
    """
    patch = {
        "metadata": {
            "annotations": {
                DEGRADED_SINCE_ANNOTATION: str(timestamp) if timestamp else None
            }
        }
    }

    apps_v1.patch_namespaced_deployment(
        name="humio-operator",
        namespace=OPERATOR_NAMESPACE,
        body=patch
    )

    if timestamp:
        logger.info(f"Set degraded_since annotation to {timestamp}")
    else:
        logger.info("Cleared degraded_since annotation")


@retry_with_backoff(operation_name="get_operator_replicas")
def get_current_operator_replicas(apps_v1) -> int:
    """
    Get the current replica count of the humio-operator deployment.

    Retryable errors: 429, 500, 502, 503, 504, connection errors
    Non-retryable: 404 (deployment not found) - raises RuntimeError
    """
    from kubernetes.client.rest import ApiException

    try:
        deployment = apps_v1.read_namespaced_deployment(
            name="humio-operator",
            namespace=OPERATOR_NAMESPACE
        )
        replicas = deployment.spec.replicas or 0
        logger.info(f"Current humio-operator replicas: {replicas}")
        return replicas
    except ApiException as e:
        if e.status == 404:
            logger.error(f"humio-operator deployment not found in namespace {OPERATOR_NAMESPACE}")
            raise RuntimeError(f"Deployment humio-operator not found in namespace {OPERATOR_NAMESPACE}")
        raise


@retry_with_backoff(operation_name="patch_operator_replicas")
def patch_operator_replicas(apps_v1, target_replicas: int) -> bool:
    """
    Patch the humio-operator deployment to scale replicas.

    This is the most critical operation - it triggers the DR failover.
    Retryable errors: 429, 500, 502, 503, 504, connection errors
    """
    patch_body = {
        "spec": {
            "replicas": target_replicas
        },
        "metadata": {
            "annotations": {
                FAILOVER_ANNOTATION: str(int(time.time())),
                DEGRADED_SINCE_ANNOTATION: None  # Clear degraded tracking
            }
        }
    }

    logger.info(f"Patching humio-operator deployment to {target_replicas} replica(s)")

    apps_v1.patch_namespaced_deployment(
        name="humio-operator",
        namespace=OPERATOR_NAMESPACE,
        body=patch_body
    )
    logger.info(f"Successfully patched humio-operator replicas to {target_replicas}")
    return True


# =============================================================================
# Core Failover Logic
# =============================================================================

def scale_humio_operator() -> dict:
    """
    Scale the Humio operator from 0 to 1 replicas.
    This is the core failover action that triggers LogScale DR recovery.

    Steps:
    1. Check secondary cluster health
    2. Get Kubernetes clients
    3. Check cooldown period
    4. Get current operator replica count
    5. Cleanup stale TLS secret
    6. Scale operator to 1 replica
    7. Disable primary TM endpoint to prevent automatic failback

    Returns:
        dict with action taken and retry statistics
    """
    _reset_retry_stats()

    try:
        logger.info(f"FAILOVER - Scaling Humio operator from 0 -> 1")

        # Step 1: Check secondary cluster health
        if not check_aks_cluster_health():
            logger.error("Secondary AKS cluster is not healthy; aborting failover")
            return {
                "action": "skipped",
                "reason": "secondary_unhealthy",
                "retry_stats": _get_retry_stats_dict()
            }

        # Step 2: Get Kubernetes clients
        apps_v1 = get_k8s_apps_client()
        core_v1 = get_k8s_core_client()

        # Step 3: Check cooldown period
        if check_cooldown(apps_v1):
            return {
                "action": "skipped",
                "reason": "cooldown_active",
                "retry_stats": _get_retry_stats_dict()
            }

        # Step 4: Get current replicas
        current_replicas = get_current_operator_replicas(apps_v1)

        if current_replicas >= 1:
            logger.info(f"humio-operator already has {current_replicas} replica(s); no action needed")
            return {
                "action": "noop",
                "current": current_replicas,
                "target": 1,
                "retry_stats": _get_retry_stats_dict()
            }

        # Step 5: Cleanup stale TLS secret
        cleanup_stale_tls_secret(core_v1, OPERATOR_NAMESPACE, HUMIOCLUSTER_NAME)

        # Step 6: Scale operator to 1 replica
        patch_operator_replicas(apps_v1, 1)

        # Step 7: Disable primary TM endpoint to prevent automatic failback
        tm_disabled = False
        try:
            tm_disabled = disable_primary_tm_endpoint()
            if not tm_disabled:
                logger.warning("Could not disable primary TM endpoint; automatic failback possible")
        except Exception as e:
            logger.warning(f"Failed to disable primary TM endpoint: {e}; automatic failback possible")

        return {
            "action": "scaled",
            "from": current_replicas,
            "to": 1,
            "primary_endpoint_disabled": tm_disabled,
            "retry_stats": _get_retry_stats_dict()
        }

    except Exception as e:
        logger.exception(f"Failed to scale Humio operator: {e}")
        return {
            "action": "failed",
            "reason": str(e),
            "retry_stats": _get_retry_stats_dict()
        }


def execute_failover_with_client(apps_v1, source: str) -> tuple:
    """
    Common failover execution logic using an existing K8s client.
    Returns (success: bool, message: str).
    """
    logger.info(f"DR failover triggered by: {source}")

    result = scale_humio_operator()

    if result["action"] == "scaled":
        msg = f"DR failover initiated by {source}: humio-operator scaled to 1 replica"
        logger.info(msg)
        return True, msg
    elif result["action"] == "noop":
        msg = f"humio-operator already running ({result['current']} replicas)"
        logger.info(msg)
        return True, msg
    elif result["action"] == "skipped":
        msg = f"Failover skipped: {result['reason']}"
        logger.info(msg)
        return True, msg
    else:
        msg = f"DR failover failed: {result.get('reason', 'unknown error')}"
        logger.error(msg)
        return False, msg


def parse_alert_fired_epoch(alert_data: dict) -> int:
    """
    Extract fired time from the common alert schema and return epoch seconds.
    Returns 0 if not found or parsing fails.
    """
    if not alert_data:
        return 0

    candidates = [
        alert_data.get("data", {}).get("essentials", {}).get("firedDateTime"),
        alert_data.get("essentials", {}).get("firedDateTime"),
        alert_data.get("data", {}).get("essentials", {}).get("alertTime"),
        alert_data.get("essentials", {}).get("alertTime"),
    ]

    for fired in candidates:
        if not fired:
            continue
        try:
            # Normalize Zulu time to offset for fromisoformat
            fired_norm = fired.replace("Z", "+00:00")
            return int(datetime.fromisoformat(fired_norm).timestamp())
        except Exception:
            continue

    return 0


def parse_alert_monitor_condition(alert_data: dict) -> str:
    """
    Extract monitorCondition from the common alert schema.
    Common values: "Fired", "Resolved".
    Returns empty string if not found.
    """
    if not alert_data:
        return ""

    candidates = [
        alert_data.get("data", {}).get("essentials", {}).get("monitorCondition"),
        alert_data.get("essentials", {}).get("monitorCondition"),
    ]

    for cond in candidates:
        if isinstance(cond, str) and cond.strip():
            return cond.strip()

    return ""


def pre_failover_holdoff_satisfied(apps_v1, start_epoch: int = 0) -> bool:
    """
    Enforce a holdoff before failover, using the degraded_since annotation.
    Returns True when the holdoff window has elapsed.
    """
    if PRE_FAILOVER_FAILURE_SECONDS <= 0:
        return True

    now = int(time.time())
    degraded_since = get_degraded_since(apps_v1)

    if degraded_since == 0:
        set_degraded_since(apps_v1, start_epoch or now)
        logger.info(
            "Recorded first failure timestamp; waiting %ss before failover",
            PRE_FAILOVER_FAILURE_SECONDS,
        )
        return False
    if start_epoch and start_epoch < degraded_since:
        set_degraded_since(apps_v1, start_epoch)

    elapsed = now - degraded_since
    if elapsed < PRE_FAILOVER_FAILURE_SECONDS:
        remaining = PRE_FAILOVER_FAILURE_SECONDS - elapsed
        logger.info("Pre-failover holdoff active: %ss remaining", remaining)
        return False

    return True


# =============================================================================
# HTTP TRIGGER - Called by Azure Monitor Alert Action Group
# =============================================================================
@app.function_name(name="dr_failover_trigger")
@app.route(route="dr_failover_trigger", methods=["POST"], auth_level=func.AuthLevel.FUNCTION)
def dr_failover_trigger(req: func.HttpRequest) -> func.HttpResponse:
    """
    HTTP trigger for DR failover - called when Azure Monitor Alert fires.

    This is the PRIMARY failover trigger mechanism. When the alert fires:
    1. Validate the alert payload
    2. Check pre-failover holdoff (endpoint must be degraded for PRE_FAILOVER_FAILURE_SECONDS)
    3. Execute failover if holdoff is satisfied

    Note: Azure Functions HTTP triggers have timeouts (~230-240s). The function
    tracks degraded state via Kubernetes annotations to handle cases where the
    holdoff spans multiple alert invocations.
    """
    start_time = time.time()

    # Outer try-except to catch ANY exception including early initialization errors
    try:
        _reset_retry_stats()

        logger.info("=" * 60)
        logger.info("DR failover HTTP trigger invoked by Azure Monitor Alert")

        # Parse alert payload
        try:
            alert_data = req.get_json()
            logger.info(f"Alert data received: {len(json.dumps(alert_data))} bytes")
        except ValueError:
            logger.warning("No JSON body in request")
            alert_data = {}

        monitor_condition = parse_alert_monitor_condition(alert_data)
        if monitor_condition:
            logger.info(f"Alert monitorCondition: {monitor_condition}")

        # Extract alert fired time
        alert_fired_epoch = parse_alert_fired_epoch(alert_data)
        if alert_fired_epoch:
            logger.info(f"Alert fired at epoch: {alert_fired_epoch}")
        else:
            alert_fired_epoch = int(time.time())
            logger.info(f"Using current time as alert epoch: {alert_fired_epoch}")

        # Get Kubernetes client
        logger.info("About to call get_k8s_apps_client()...")
        import sys
        sys.stdout.flush()
        sys.stderr.flush()

        try:
            apps_v1 = get_k8s_apps_client()
            logger.info("Kubernetes client obtained successfully")
        except Exception as k8s_err:
            logger.exception(f"Failed to get K8s client: {k8s_err}")
            # If this is an alert resolution, don't error/retry; we can't take action anyway.
            if monitor_condition.lower() == "resolved":
                return func.HttpResponse(
                    json.dumps({
                        "status": "resolved",
                        "warning": "failed_to_connect_k8s_to_clear_holdoff",
                        "retry_stats": _get_retry_stats_dict(),
                    }),
                    status_code=200,
                    mimetype="application/json",
                )
            raise

        # If alert is resolved, clear holdoff tracking and exit (prevents stale degraded-since causing instant failover later)
        if monitor_condition.lower() == "resolved":
            try:
                set_degraded_since(apps_v1, 0)
            except Exception as e:
                logger.exception(f"Failed to clear degraded_since annotation on resolve: {e}")
                return func.HttpResponse(
                    json.dumps({
                        "status": "resolved",
                        "warning": "failed_to_clear_degraded_since",
                        "retry_stats": _get_retry_stats_dict(),
                    }),
                    status_code=200,
                    mimetype="application/json",
                )

            return func.HttpResponse(
                json.dumps({
                    "status": "resolved",
                    "action": "cleared_degraded_since",
                    "retry_stats": _get_retry_stats_dict(),
                }),
                status_code=200,
                mimetype="application/json",
            )

        # Validate primary is still unhealthy; if not, clear holdoff tracking and exit.
        try:
            endpoint_status, monitor_status = get_traffic_manager_endpoint_status()
            if monitor_status:
                logger.info(
                    "Traffic Manager endpoint status: endpointStatus=%s endpointMonitorStatus=%s",
                    endpoint_status,
                    monitor_status,
                )
            if isinstance(monitor_status, str) and monitor_status.lower() == "online":
                logger.info("Primary endpoint is Online; skipping failover and clearing holdoff tracking")
                try:
                    set_degraded_since(apps_v1, 0)
                except Exception as e:
                    logger.exception(f"Failed to clear degraded_since annotation: {e}")
                return func.HttpResponse(
                    json.dumps({
                        "status": "skipped",
                        "reason": "primary_online",
                        "traffic_manager": {
                            "endpoint_status": endpoint_status,
                            "monitor_status": monitor_status,
                        },
                        "retry_stats": _get_retry_stats_dict(),
                    }),
                    status_code=200,
                    mimetype="application/json",
                )
        except Exception as e:
            # Don't block failover on TM polling failures; the alert itself is already TM-based.
            logger.warning(f"Traffic Manager status check failed; proceeding without TM validation: {e}")

        # Check cooldown period
        if check_cooldown(apps_v1):
            msg = "Failover skipped: cooldown period active"
            logger.info(msg)
            return func.HttpResponse(
                json.dumps({
                    "status": "skipped",
                    "reason": "cooldown_active",
                    "retry_stats": _get_retry_stats_dict(),
                }),
                status_code=200,
                mimetype="application/json",
            )

        # Check pre-failover holdoff
        if not pre_failover_holdoff_satisfied(apps_v1, alert_fired_epoch):
            msg = f"Pre-failover holdoff active, waiting for {PRE_FAILOVER_FAILURE_SECONDS}s of continuous failure"
            logger.info(msg)
            return func.HttpResponse(
                json.dumps({
                    "status": "waiting",
                    "reason": "pre_failover_holdoff",
                    "threshold_seconds": PRE_FAILOVER_FAILURE_SECONDS,
                    "retry_stats": _get_retry_stats_dict(),
                }),
                status_code=202,
                mimetype="application/json",
            )

        # Execute failover
        success, message = execute_failover_with_client(apps_v1, "HTTP trigger (Alert)")

        status_code = 200 if success else 500
        logger.info(f"Total execution time: {time.time() - start_time:.2f}s")
        logger.info("=" * 60)

        return func.HttpResponse(
            json.dumps({
                "status": "success" if success else "failed",
                "message": message,
                "alert_fired_epoch": alert_fired_epoch,
                "retry_stats": _get_retry_stats_dict(),
            }),
            status_code=status_code,
            mimetype="application/json",
        )

    except Exception as e:
        logger.exception(f"HTTP trigger error: {e}")
        # Safely get retry stats - don't let a nested exception crash the error handler
        try:
            stats = _get_retry_stats_dict()
        except Exception:
            stats = {"error": "failed to get retry stats"}

        return func.HttpResponse(
            json.dumps({
                "status": "error",
                "message": str(e),
                "retry_stats": stats,
            }),
            status_code=500,
            mimetype="application/json",
        )


# =============================================================================
# HEALTH CHECK - Quick connectivity test endpoint
# =============================================================================
@app.function_name(name="health_check")
@app.route(route="health", methods=["GET"], auth_level=func.AuthLevel.ANONYMOUS)
def health_check(req: func.HttpRequest) -> func.HttpResponse:
    """
    Health check endpoint for monitoring function availability.
    Returns OK if the function can authenticate to Azure.
    """
    try:
        # Quick test - just verify we can create a credential
        credential = _get_azure_credential()
        return func.HttpResponse(
            json.dumps({
                "status": "OK",
                "cluster": AKS_CLUSTER_NAME,
                "namespace": OPERATOR_NAMESPACE,
                "humiocluster": HUMIOCLUSTER_NAME,
                "timestamp": datetime.utcnow().isoformat()
            }),
            status_code=200,
            mimetype="application/json"
        )
    except Exception as e:
        return func.HttpResponse(
            json.dumps({
                "status": "UNHEALTHY",
                "error": str(e),
                "timestamp": datetime.utcnow().isoformat()
            }),
            status_code=503,
            mimetype="application/json"
        )
