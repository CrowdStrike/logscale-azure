# Effective location for Function App resources (allows override for quota constraints)
locals {
  function_location = coalesce(var.function_app_location, var.location)
  # Path to function source code
  function_src_path = "${path.module}/src"

  # Extract Traffic Manager profile ID from endpoint ID
  # Endpoint ID format: /subscriptions/.../trafficManagerProfiles/<profile>/ExternalEndpoints/<endpoint>
  # Profile ID format:  /subscriptions/.../trafficManagerProfiles/<profile>
  traffic_manager_profile_id = join("/", slice(split("/", var.primary_traffic_manager_endpoint_id), 0, 9))

  # Extract endpoint name for dimension filter
  traffic_manager_endpoint_name = element(split("/", var.primary_traffic_manager_endpoint_id), length(split("/", var.primary_traffic_manager_endpoint_id)) - 1)

  # Extract Traffic Manager profile name and resource group
  traffic_manager_profile_name   = element(split("/", var.primary_traffic_manager_endpoint_id), 8)
  traffic_manager_resource_group = element(split("/", var.primary_traffic_manager_endpoint_id), 4)

  # Determine if SKU supports "Always On" (not supported on Consumption Y1)
  supports_always_on = !contains(["Y1"], var.function_app_sku)

  # Function URL with authentication key for Action Group
  # The Action Group's azure_function_receiver requires the function key to be included
  # in the http_trigger_url to pass FunctionAuthorizationRequirement validation
  function_trigger_url_with_key = "https://${azurerm_linux_function_app.dr_failover.default_hostname}/api/dr_failover_trigger?code=${data.azurerm_function_app_host_keys.dr_failover.default_function_key}"
}

# Get current subscription for scope construction
data "azurerm_subscription" "current" {}

# Get AKS cluster for role assignment scope
data "azurerm_kubernetes_cluster" "aks" {
  name                = var.aks_cluster_name
  resource_group_name = var.aks_resource_group
}

# Storage account for Function App (no network restrictions)
# Azure Consumption Plan requires unrestricted storage account access
resource "azurerm_storage_account" "function_storage" {
  name                     = "${replace(var.name_prefix, "-", "")}drfunc"
  resource_group_name      = var.resource_group_name
  location                 = local.function_location
  account_tier             = "Standard"
  account_replication_type = "LRS"

  # No network restrictions - required for Consumption plan
  public_network_access_enabled = true

  tags = var.tags
}

# App Service Plan for Function App
# Y1 = Consumption (cheapest, but may have quota limitations in some regions)
# EP1/EP2/EP3 = Premium (higher cost, but uses different quota pool)
resource "azurerm_service_plan" "dr_function" {
  name                = "${var.name_prefix}-dr-func-plan"
  resource_group_name = var.resource_group_name
  location            = local.function_location
  os_type             = "Linux"
  sku_name            = var.function_app_sku

  tags = var.tags
}

# Application Insights for function monitoring and logging
# Note: Azure now requires workspace-based Application Insights
resource "azurerm_log_analytics_workspace" "dr_function" {
  name                = "${var.name_prefix}-dr-func-logs"
  location            = local.function_location
  resource_group_name = var.resource_group_name
  sku                 = "PerGB2018"
  retention_in_days   = 30

  tags = var.tags
}

resource "azurerm_application_insights" "dr_function" {
  name                = "${var.name_prefix}-dr-func-insights"
  location            = local.function_location
  resource_group_name = var.resource_group_name
  workspace_id        = azurerm_log_analytics_workspace.dr_function.id
  application_type    = "web"

  tags = var.tags
}

# Create zip archive of function code (must be created before function app)
data "archive_file" "function_zip" {
  type        = "zip"
  source_dir  = local.function_src_path
  output_path = "${path.module}/function_app.zip"
}

# Linux Function App with Python runtime
resource "azurerm_linux_function_app" "dr_failover" {
  name                       = "${var.name_prefix}-dr-failover"
  resource_group_name        = var.resource_group_name
  location                   = local.function_location
  service_plan_id            = azurerm_service_plan.dr_function.id
  storage_account_name       = azurerm_storage_account.function_storage.name
  storage_account_access_key = azurerm_storage_account.function_storage.primary_access_key

  # Security: Enforce HTTPS only
  https_only = true

  # VNet integration: route all outbound traffic through the dedicated subnet → NAT gateway.
  # This gives the function a deterministic outbound IP (the NAT GW's public IP) that is
  # already in the AKS authorizedIpRanges, avoiding ConnectTimeoutError from unpredictable
  # Consumption-plan outbound IPs.
  virtual_network_subnet_id = var.virtual_network_subnet_id

  # Deploy function code using native zip_deploy_file
  # SCM_DO_BUILD_DURING_DEPLOYMENT=true ensures Python dependencies are installed
  zip_deploy_file = data.archive_file.function_zip.output_path

  site_config {
    # Enable Always On for non-Consumption plans to improve cold start and reliability
    always_on = local.supports_always_on

    # Security: Require HTTPS and minimum TLS version
    ftps_state          = "Disabled"
    minimum_tls_version = "1.2"

    application_stack {
      python_version = "3.11"
    }

    cors {
      allowed_origins = ["https://portal.azure.com"]
    }

    # Application Insights integration for logging
    application_insights_connection_string = azurerm_application_insights.dr_function.connection_string
    application_insights_key               = azurerm_application_insights.dr_function.instrumentation_key

    # Security: Restrict access to Azure Monitor Action Groups only
    # Azure Action Groups use the AzureCloud service tag to call webhooks/functions
    # This ensures only Azure Monitor alerts can trigger the DR failover function
    ip_restriction_default_action = "Deny"

    ip_restriction {
      name        = "AllowAzureMonitor"
      service_tag = "ActionGroup"
      priority    = 100
      action      = "Allow"
    }

    # SCM (deployment) site restrictions - deny all external access by default
    scm_ip_restriction_default_action = "Deny"

    scm_ip_restriction {
      name        = "AllowAzureCloud"
      service_tag = "AzureCloud"
      priority    = 100
      action      = "Allow"
    }

    dynamic "scm_ip_restriction" {
      for_each = var.scm_allowed_ip_ranges
      content {
        name       = "AllowDeployer-${scm_ip_restriction.key}"
        ip_address = scm_ip_restriction.value
        priority   = 200 + scm_ip_restriction.key
        action     = "Allow"
      }
    }
  }

  app_settings = {
    # Azure subscription ID (required for Consumption Plan - IMDS not available)
    AZURE_SUBSCRIPTION_ID = data.azurerm_subscription.current.subscription_id

    # AKS cluster configuration
    AKS_CLUSTER_NAME   = var.aks_cluster_name
    AKS_RESOURCE_GROUP = var.aks_resource_group
    OPERATOR_NAMESPACE = var.operator_namespace
    HUMIOCLUSTER_NAME  = var.humiocluster_name

    # Failover configuration
    PRE_FAILOVER_FAILURE_SECONDS = tostring(var.pre_failover_failure_seconds)
    COOLDOWN_SECONDS             = tostring(var.cooldown_seconds)
    MAX_RETRIES                  = tostring(var.max_retries)

    # Traffic Manager configuration (used for validation and for clearing holdoff tracking on resolve)
    TM_PROFILE_NAME   = local.traffic_manager_profile_name
    TM_RESOURCE_GROUP = local.traffic_manager_resource_group
    TM_ENDPOINT_NAME  = local.traffic_manager_endpoint_name

    # Azure Functions runtime configuration
    FUNCTIONS_WORKER_RUNTIME = "python"
    AzureWebJobsFeatureFlags = "EnableWorkerIndexing"

    # Enable build during deployment to install Python dependencies from requirements.txt
    SCM_DO_BUILD_DURING_DEPLOYMENT = "true"

    # Isolate worker dependencies to prevent conflicts with kubernetes/azure SDK packages
    PYTHON_ISOLATE_WORKER_DEPENDENCIES = "1"

    # Enable debug logging for troubleshooting
    PYTHON_ENABLE_DEBUG_LOGGING = "1"

    # Route ALL outbound traffic through VNet (not just RFC1918 ranges).
    # Required so calls to the AKS public API endpoint go via VNet → NAT GW.
    WEBSITE_VNET_ROUTE_ALL = var.virtual_network_subnet_id != null ? "1" : "0"

    # Force redeployment when function code changes
    # This hash changes whenever any file in src/ is modified, triggering Terraform to update the Function App
    FUNCTION_CODE_HASH = data.archive_file.function_zip.output_base64sha256
  }

  identity {
    type = "SystemAssigned"
  }

  tags = var.tags
}

# Retrieve Function App host keys for Action Group authentication
# This data source fetches the function keys after the Function App is deployed
# The default_function_key is used to authenticate Action Group calls to the HTTP trigger
data "azurerm_function_app_host_keys" "dr_failover" {
  name                = azurerm_linux_function_app.dr_failover.name
  resource_group_name = var.resource_group_name

  depends_on = [azurerm_linux_function_app.dr_failover]
}

# Role assignment to allow Function App to manage AKS
resource "azurerm_role_assignment" "function_aks_admin" {
  scope                = data.azurerm_kubernetes_cluster.aks.id
  role_definition_name = "Azure Kubernetes Service Cluster Admin Role"
  principal_id         = azurerm_linux_function_app.dr_failover.identity[0].principal_id
}

# Role assignment to allow Function App to manage Traffic Manager endpoints
# "Traffic Manager Contributor" grants permission to disable the primary endpoint
# after failover, preventing automatic failback when the primary recovers.
# Scoped to the TM profile only (not subscription-wide).
resource "azurerm_role_assignment" "function_tm_contributor" {
  scope                = local.traffic_manager_profile_id
  role_definition_name = "Traffic Manager Contributor"
  principal_id         = azurerm_linux_function_app.dr_failover.identity[0].principal_id
}

# Action Group to trigger the Function App
# Uses the function key in the URL to satisfy FunctionAuthorizationRequirement
resource "azurerm_monitor_action_group" "dr_failover" {
  name                = "${var.name_prefix}-dr-failover-ag"
  resource_group_name = var.resource_group_name
  short_name          = "drfailover"

  azure_function_receiver {
    name                     = "dr-failover-trigger"
    function_app_resource_id = azurerm_linux_function_app.dr_failover.id
    function_name            = "dr_failover_trigger"
    http_trigger_url         = local.function_trigger_url_with_key
    use_common_alert_schema  = true
  }

  tags = var.tags
}

# Metric Alert to detect when primary endpoint is unhealthy
resource "azurerm_monitor_metric_alert" "primary_unhealthy" {
  name                = "${var.name_prefix}-primary-unhealthy"
  resource_group_name = var.resource_group_name
  scopes              = [local.traffic_manager_profile_id]
  description         = "Alert when primary Traffic Manager endpoint becomes unhealthy"
  severity            = 1
  frequency           = "PT1M"
  window_size         = "PT1M"

  # Disable auto-mitigation so the alert fires on EVERY evaluation cycle while
  # the condition is true. The DR failover function uses a holdoff annotation
  # (degraded-since) across multiple invocations to confirm the primary has been
  # down for PRE_FAILOVER_FAILURE_SECONDS before executing failover. With
  # auto_mitigate=true (default), Azure fires the action group only once per
  # incident, which prevents the holdoff from ever being satisfied.
  auto_mitigate = false

  # Required for cross-resource-group metric evaluation with skip_metric_validation
  target_resource_type     = "Microsoft.Network/trafficManagerProfiles"
  target_resource_location = "global"

  criteria {
    metric_namespace = "Microsoft.Network/trafficManagerProfiles"
    metric_name      = "ProbeAgentCurrentEndpointStateByProfileResourceId"
    aggregation      = "Maximum"
    operator         = "LessThan"
    threshold        = 1

    # Skip metric validation to allow alert creation even if metric is temporarily unavailable
    skip_metric_validation = true

    # NOTE: Dimension filter for EndpointName was removed because Azure does not
    # reliably populate this dimension in metric data, causing the alert to never
    # fire. Without the filter, the alert fires when ANY endpoint in the profile
    # becomes unhealthy (max < 1). This is acceptable because:
    #   - The secondary is expected to be Degraded (no LogScale pods in standby)
    #   - The metric max=1 when the primary is healthy (even if secondary is Degraded)
    #   - The metric max=0 only when the primary is ALSO unhealthy
    # The Azure Function handles holdoff/cooldown to prevent false positives.
  }

  action {
    action_group_id = azurerm_monitor_action_group.dr_failover.id
  }

  tags = var.tags
}

# Traffic Manager secondary endpoint registration
# count guard: AGC gateway FQDN is empty on first deploy; populates on re-apply once gateway is programmed
resource "azapi_resource" "traffic_manager_secondary_endpoint" {
  count = var.secondary_endpoint_target != "" ? 1 : 0

  type      = "Microsoft.Network/trafficManagerProfiles/externalEndpoints@2022-04-01"
  name      = "${var.name_prefix}-secondary"
  parent_id = local.traffic_manager_profile_id

  body = {
    properties = {
      target         = var.secondary_endpoint_target
      endpointStatus = "Enabled"
      priority       = 2
    }
  }
}
