# =============================================================================
# Workspace Validation
# =============================================================================
variable "workspace_name" {
  description = "Expected Terraform workspace name. Must match terraform.workspace to prevent applying wrong tfvars to wrong workspace."
  type        = string
  default     = ""
}

# =============================================================================
# Azure Core Configuration
# =============================================================================
variable "azure_subscription_id" {
  type        = string
  description = "Subscription ID where you will build Azure resources. It is expected that you will be Owner of this subscription."
}

variable "azure_environment" {
  type        = string
  description = "Azure cloud enviroment to use for your resources. Values include: public, usgovernment, german, and china."
  default     = "public"

  validation {
    condition     = contains(["public", "usgovernment", "german", "china"], var.azure_environment)
    error_message = "Invalid Azure environment specified. Expected one of the following values: public, usgovernment, german, china"
  }
}

variable "azure_resource_group_region" {
  type        = string
  description = "The Azure cloud region for the resource group and associated resources."

  validation {
    condition     = contains(["eastus", "eastus2", "westus", "westus2", "centralus", "westeurope", "northeurope", "southeastasia", "canadacentral", "uksouth"], var.azure_resource_group_region)
    error_message = "Invalid Azure region specified. Expected one of the following values: eastus, eastus2, westus, westus2, centralus, westeurope, northeurope, southeastasia, canadacentral, uksouth"
  }
}

variable "resource_name_prefix" {
  type        = string
  default     = "log"
  description = "Identifier attached to named resources to help them stand out. Must be 8 or fewer characters which can include lower case, numbers, and hyphens."

  validation {
    condition     = length(var.resource_name_prefix) <= 8 && can(regex("^[a-z0-9-]*$", var.resource_name_prefix))
    error_message = "The resource_name_prefix is invalid."
  }
}

variable "azure_vnet_address_space" {
  type        = list(any)
  description = "Address space to assign to the virtual network that will resources associated to the kubernetes cluster."
  default     = ["172.16.0.0/16"]
}
variable "network_subnet_aks_system_nodes" {
  type        = list(any)
  description = "Subnet for kubernetes system nodes. In the basic architecture, this will also be where ingress nodes are placed."
  default     = ["172.16.0.0/24"]
}

variable "network_subnet_kafka_nodes" {
  type        = list(any)
  description = "Subnet for kubernetes node pool hosting the strimzi kafka nodes"
  default     = ["172.16.2.0/24"]
}

variable "network_subnet_aks_logscale_digest_nodes" {
  type        = list(any)
  description = "Subnet for the kubernetes node pool hosting logscale digest nodes."
  default     = ["172.16.3.0/24"]
}

variable "network_subnet_aks_ingress_nodes" {
  type        = list(any)
  description = "A list of networks to associate to the ingress node subnet."
  default     = ["172.16.4.0/24"]
}

variable "network_subnet_aks_ingest_nodes" {
  type        = list(any)
  description = "A list of networks to associate to the ingress node subnet."
  default     = ["172.16.5.0/24"]
}

variable "network_subnet_aks_ui_nodes" {
  type        = list(any)
  description = "A list of networks to associate to the ingress node subnet."
  default     = ["172.16.6.0/24"]
}

variable "tags" {
  type        = map(any)
  description = "A map of tags to apply to all created resources."
  default     = {}
}

variable "admin_username" {
  type        = string
  description = "Admin username for ssh access to resources."
  default     = "lsroot"
}

variable "admin_ssh_pubkey" {
  type        = string
  description = "Path to SSH public key file for AKS node access (e.g., '~/.ssh/id_rsa.pub')"
}

variable "ip_ranges_allowed_storage_account_access" {
  type        = list(any)
  description = "IP ranges allowed to access created storage containers"
  default     = []
}

variable "ip_ranges_allowed_to_kubeapi" {
  type        = list(any)
  description = "IP ranges allowed to access the public kubernetes api. Setting to null allows public access."
  default     = []
}

variable "ip_ranges_allowed_https" {
  type        = list(any)
  description = "List of IP Ranges that can access the ingress frontend for UI and logscale API operations, including ingestion."
  default     = []
}

variable "ip_ranges_allowed_kv_access" {
  type        = list(any)
  description = "List of IP Ranges that can access the key vault. Setting to null allows public access."
  default     = []
}

variable "kubernetes_private_cluster_enabled" {
  type        = bool
  default     = false
  description = "When true, the kubernetes API is only accessible from internal networks. When false, the API is available to the list of IP ranges provided in variable ip_ranges_allowed_to_kubeapi."
}

variable "logscale_cluster_type" {
  description = "Logscale cluster type"
  type        = string

  validation {
    condition     = contains(["basic", "ingress", "dedicated-ui", "advanced"], var.logscale_cluster_type)
    error_message = "logscale_cluster_type must be one of: basic, ingress, dedicated-ui or advanced"
  }
}

variable "alb_controller_version" {
  description = "Helm chart version for the ALB controller (oci://mcr.microsoft.com/application-lb/charts/alb-controller)."
  type        = string
  default     = "1.10.27"
}

variable "logscale_cluster_size" {
  description = "Size of the cluster to build in Azure. Reference cluster_size.tpl for definitions."
  type        = string
  default     = "xsmall"

  validation {
    condition     = contains(["xsmall", "small", "medium", "large", "xlarge"], var.logscale_cluster_size)
    error_message = "logscale_cluster_size must be one of: xsmall, small, medium, large, xlarge"
  }
}

variable "kv_purge_protection_enabled" {
  description = "Enable purge protection for KV resources"
  type        = bool
  default     = true
}

variable "kv_enabled_for_deployment" {
  description = "Allow virtual machines to retrieve certificates stored as secrets in the vault"
  type        = bool
  default     = true
}

variable "kv_enabled_for_disk_encryption" {
  type        = bool
  default     = true
  description = "Allow azure disk encryption to retrieve and unwrap keys in the vault"
}

variable "kv_soft_delete_retention_days" {
  type        = number
  default     = 7
  description = "The number of days to retain items once soft-deleted. Values can be 7-90"

  validation {
    condition     = var.kv_soft_delete_retention_days >= 7 && var.kv_soft_delete_retention_days <= 90
    error_message = "kv_soft_delete_retention_days must be between 7 and 90"
  }
}
variable "logscale_account_replication" {
  description = "The type of replication to use with the logscale storage account."
  type        = string
  default     = "LRS"
  validation {
    condition     = contains(["LRS", "GRS", "RAGRS", "ZRS", "GZRS", "RAGZRS"], var.logscale_account_replication)
    error_message = "Storage replication must be one of: LRS, GRS, RAGRS, ZRS, GZRS or RAGZRS"
  }
}

variable "logscale_account_tier" {
  type        = string
  description = "Storage account tier."
  default     = "Standard"
  validation {
    condition     = contains(["Standard", "Premium"], var.logscale_account_tier)
    error_message = "Storage account tier for storage must be one of: Standard, Premium"
  }
}

variable "logscale_account_kind" {
  type        = string
  description = "The type of storage account to create."
  default     = "StorageV2"
  validation {
    condition     = contains(["BlobStorage", "BlockBlobStorage", "FileStorage", "Storage", "StorageV2"], var.logscale_account_kind)
    error_message = "Storage account kind must be one of: BlobStorage, BlockBlobStorage, FileStorage, Storage and StorageV2"
  }

}

variable "aks_azure_policy_enabled" {
  type        = bool
  description = "Enable the Azure Policy for AKS add-on allowing for security scanning of kubernetes resources."
  default     = "true"
}

variable "aks_cost_analysis_enabled" {
  type        = bool
  description = "Enable cost analysis for this AKS cluster?"
  default     = "true"
}

variable "enable_azure_ddos_protection" {
  type        = bool
  description = "Enable DDOS protection for the vnet created by this terraform. Note: DDOS protection will significantly increase the cost of this subscription."
  default     = false
}

variable "set_kv_expiration_dates" {
  type        = bool
  description = "Setting expiration dates on vault secrets will help ensure that secrets are not retained forever but it's not always feasible to have static expiration dates. Set this to false to disable expirations."
  default     = true
}

variable "azure_keyvault_secret_expiration_days" {
  type        = number
  description = "This ensures that secrets stored in Azure KeyVault expire after X number of days so they are not retained forever. This expiration date will update with every terraform run."
  default     = 60
}

variable "enable_auditlogging_to_storage" {
  description = "Enable audit logging to a target storage account"
  default     = false
  type        = bool
}

variable "enable_auditlogging_to_eventhub" {
  description = "Enable audit logging to a target eventhub."
  default     = false
  type        = bool
}

variable "enable_auditlogging_to_loganalytics" {
  description = "Enable audit logging to a target log analytics workspace."
  default     = false
  type        = bool
}

variable "enable_kv_metrics_diag_logging" {
  description = "When sending diagnostic logs for the eventhub resource, we can optionally enable metrics as well."
  default     = false
  type        = bool
}

variable "diag_logging_storage_account_id" {
  description = "The target storage account id where audit logging will be sent."
  default     = null
  type        = string
}

variable "diag_logging_eventhub_name" {
  description = "The target eventhub name where audit logging will be sent. Use in conjuction with the eventhub_authorization_rule_id"
  default     = null
  type        = string
}

variable "diag_logging_eventhub_authorization_rule_id" {
  description = "The rule ID allowing authorization to the eventhub."
  default     = null
  type        = string
}

variable "diag_logging_loganalytics_id" {
  description = "The ID of the log analytics workspace to send diagnostic logging."
  default     = null
  type        = string
}

variable "azure_availability_zones" {
  description = "The availability zones to use with your kubernetes cluster. Defaults to null making the cluster regional with no guarantee of HA in the event of zone outage."
  default     = null
  type        = list(any)
}

variable "provision_kafka_servers" {
  description = "Set this to true to provision strimzi kafka within this kubernetes cluster. It should be false if you are bringing your own kafka implementation."
  default     = true
  type        = bool
}

variable "aks_kubernetes_version" {
  default     = null
  type        = string
  description = "Allows specification of the kubernetes version for AKS. Default of 'null' forces use of the latest recommended version at time of provisioning."
}

variable "k8s_automatic_upgrade_channel" {
  default     = "patch"
  type        = string
  description = "Upgrade channel for the kubernetes cluster."

  validation {
    condition     = contains(["none", "patch", "stable", "rapid", "node-image"], var.k8s_automatic_upgrade_channel)
    error_message = "Invalid upgrade channel specified for AKS. Refer to https://learn.microsoft.com/en-us/azure/aks/auto-upgrade-cluster?tabs=azure-cli#cluster-auto-upgrade-channels for more information on upgrade channels."
  }
}

variable "k8s_node_os_upgrade_channel" {
  default     = "SecurityPatch"
  type        = string
  description = "Upgrade channel for the kubernetes nodes."

  validation {
    condition     = contains(["None", "NodeImage", "SecurityPatch", "Unmanaged"], var.k8s_node_os_upgrade_channel)
    error_message = "Invalid upgrade channel specified for AKS nodes. Refer to https://learn.microsoft.com/en-us/azure/aks/auto-upgrade-node-os-image?tabs=azure-cli#channels-for-node-os-image-upgrades for more information on upgrade channels."
  }
}

variable "k8s_general_maintenance_windows" {
  type = list(object({
    day   = string
    hours = list(number)
  }))
  description = "This specifies when maintenance operations can be performed on the cluster and will take priority when more specific schedules are not set (i.e. maintenance_window_auto_upgrade, maintenance_window_node_os)."
  default = [
    {
      day   = "Sunday"
      hours = [2, 3, 4]
    }
  ]
}

# These windows assume a weekly or relativemonthly approach. Additional options are available but will not work with the current terraform implementation.
variable "k8s_maintenance_window_auto_upgrade" {
  type = object({
    frequency   = string           # "Weekly", "RelativeMonthly"
    interval    = number           # How often the schedule occurs (e.g., every 1 week/month)
    duration    = number           # Length of maintenance window in hours
    day_of_week = string           # Required for Weekly frequency
    utc_offset  = string           # e.g., "+00:00", "-07:00"
    start_time  = string           # 24-hour format "HH:mm"
    week_index  = optional(string) # Required when frequency is RelativeMonthly
  })
  description = "Allows for more granular control over AKS auto upgrades"
  default     = null
}

variable "k8s_maintenance_window_node_os" {
  type = object({
    frequency   = string           # "Weekly", "RelativeMonthly"
    interval    = number           # How often the schedule occurs (e.g., every 1 week/month)
    duration    = number           # Length of maintenance window in hours
    day_of_week = string           # Required for Weekly / RelativeMonthly frequency
    utc_offset  = string           # e.g., "+00:00", "-07:00"
    start_time  = string           # 24-hour format "HH:mm"
    week_index  = optional(string) # Required when frequency is RelativeMonthly
  })
  description = "Sets a maintenance window for OS upgrades to AKS nodes."
  default     = null
}

variable "logscale_lb_internal_only" {
  description = "Setting to true will remove the ability to generate Let's Encrypt certificates in addition to removing public access to the ingress load balancer."
  type        = bool
  default     = false
}

variable "use_own_certificate_for_ingress" {
  default     = false
  type        = bool
  description = "Set to true if you plan to bring your own certificate for logscale ingest/ui access."
}

variable "extra_user_logscale_envvars" {
  type = list(object({
    name  = string,
    value = optional(string)
    valueFrom = optional(object({
      secretKeyRef = object({
        name = string
        key  = string
      })
    }))
  }))
  description = "Additional environment variables passed into the LogScale cluster. Supports string values and kubernetes secret refs."
  default     = []
}

variable "logscale_license" {
  description = "Your logscale license data."
  type        = string
}

variable "cert_issuer_email" {
  description = "Certificates issuer email address used with certificates provisioned in the cluster."
  type        = string
}

variable "logscale_cluster_k8s_namespace_name" {
  description = "Kubernetes namespace name for LogScale deployment"
  type        = string
  default     = "logging"
}

variable "existing_logscale_namespace" {
  description = "When true, skip namespace creation (assumes namespace already exists). When false, create the namespace."
  type        = bool
  default     = false
}

# =============================================================================
# DR (Disaster Recovery) Configuration Variables
# =============================================================================

variable "dr" {
  description = "DR deployment mode. Set to \"\" to disable DR features, \"active\" for the primary cluster, and \"standby\" for the secondary cluster."
  type        = string
  default     = ""

  validation {
    condition     = contains(["", "active", "standby"], var.dr)
    error_message = "dr must be one of: \"\" (disabled), active, standby"
  }
}

# For DR clusters (standby or active) during two-phase promotion:
#   - Phase 1: Set to false so digest pod serves all traffic while dedicated pools scale up
#   - Phase 2: Set to true after UI/ingest pods are ready
# For non-DR clusters (dr=""): This variable is ignored by the downstream logscale module
variable "dr_use_dedicated_routing" {
  description = "Enable dedicated pool routing for DR clusters. Set to false during two-phase promotion for zero-downtime failover. Ignored when dr is empty."
  type        = bool
  default     = true
}



variable "primary_remote_state_config" {
  description = "Remote state configuration to fetch primary cluster outputs. Required for secondary (standby) deployments."
  type = object({
    backend   = string
    workspace = string
    config    = map(string)
  })
  default = null
}

variable "secondary_remote_state_config" {
  description = "Remote state configuration to fetch secondary cluster outputs. Used by primary to discover secondary AKS outbound IPs for storage firewall merging."
  type = object({
    backend   = string
    workspace = string
    config    = map(string)
  })
  default = null
}

variable "azure_recover_from_accountname" {
  description = "Primary storage account name for DR recovery (fallback if remote state unavailable). Maps to AZURE_RECOVER_FROM_ACCOUNTNAME."
  type        = string
  default     = ""
}

variable "azure_recover_from_bucket" {
  description = "Primary container name for DR recovery. Maps to AZURE_RECOVER_FROM_BUCKET."
  type        = string
  default     = ""
}

variable "azure_recover_from_replace_region" {
  description = "Region replacement mapping for snapshot patching (format: old_region/new_region). Maps to AZURE_RECOVER_FROM_REPLACE_REGION."
  type        = string
  default     = ""
}

variable "existing_storage_encryption_key" {
  description = "Existing storage encryption key for DR recovery. Used when remote state is unavailable."
  type        = string
  default     = ""
  sensitive   = true
}

variable "azure_recover_from_accountkey" {
  description = "Primary storage account key for DR recovery (fallback if remote state unavailable). Maps to AZURE_RECOVER_FROM_ACCOUNTKEY."
  type        = string
  default     = ""
  sensitive   = true
}

variable "azure_recover_from_object_key_prefix" {
  description = "Primary storage object key prefix for DR recovery (fallback if remote state unavailable). Maps to AZURE_RECOVER_FROM_OBJECT_KEY_PREFIX. This tells the secondary where to find snapshots in the primary bucket."
  type        = string
  default     = ""
}

variable "manage_traffic_manager" {
  description = "Whether this workspace manages Traffic Manager resources. Only ONE workspace should manage Traffic Manager (typically the primary/active)."
  type        = bool
  default     = false
}

variable "global_logscale_hostname" {
  description = "Hostname for the global DR FQDN (e.g., 'logscale-dr' creates logscale-dr.example.com)."
  type        = string
  default     = "logscale-dr"
}

variable "traffic_manager_dns_zone_name" {
  description = "DNS zone name for Traffic Manager host header and global DR records (e.g., 'azure-dr.humio.net')."
  type        = string
  default     = ""
}

variable "traffic_manager_dns_zone_resource_group" {
  description = "Resource group containing the Azure DNS zone. Leave empty when DNS is managed externally (e.g., AWS Route 53)."
  type        = string
  default     = ""
}

variable "traffic_manager_create_dns_record" {
  description = "Whether to create the CNAME record in Azure DNS. Set to false when DNS is managed externally (e.g., AWS Route 53)."
  type        = bool
  default     = false
}

variable "dr_failover_function_enabled" {
  description = "Enable the Azure Function-based DR failover automation on standby cluster."
  type        = bool
  default     = true
}

variable "dr_failover_function_pre_failover_failure_seconds" {
  description = "Seconds of continuous failure before triggering failover (0-600)."
  type        = number
  default     = 180

  validation {
    condition     = var.dr_failover_function_pre_failover_failure_seconds >= 0 && var.dr_failover_function_pre_failover_failure_seconds <= 600
    error_message = "dr_failover_function_pre_failover_failure_seconds must be between 0 and 600"
  }
}

variable "dr_failover_function_cooldown_seconds" {
  description = "Cooldown period after failover before another can trigger (0-3600)."
  type        = number
  default     = 300

  validation {
    condition     = var.dr_failover_function_cooldown_seconds >= 0 && var.dr_failover_function_cooldown_seconds <= 3600
    error_message = "dr_failover_function_cooldown_seconds must be between 0 and 3600"
  }
}

variable "dr_failover_function_max_retries" {
  description = "Maximum retry attempts for failover operation (0-10)."
  type        = number
  default     = 3

  validation {
    condition     = var.dr_failover_function_max_retries >= 0 && var.dr_failover_function_max_retries <= 10
    error_message = "dr_failover_function_max_retries must be between 0 and 10"
  }
}

variable "dr_failover_function_location" {
  description = "Azure region for the DR failover Function App. If not set, defaults to the resource group region. Useful when quota is unavailable in the primary region."
  type        = string
  default     = null
}

variable "dr_failover_function_sku" {
  description = "SKU for the Function App Service Plan. EP1 (Elastic Premium) is required for VNet integration which provides reliable AKS API connectivity. Y1 (Consumption) does NOT support VNet integration and will fail with authorizedIpRanges."
  type        = string
  # EP1 (Elastic Premium) is the minimum SKU that supports VNet integration,
  # which is required when AKS uses authorizedIpRanges.
  default     = "EP1"

  validation {
    condition     = contains(["Y1", "EP1", "EP2", "EP3", "B1", "B2", "B3", "S1", "S2", "S3", "P1v2", "P2v2", "P3v2"], var.dr_failover_function_sku)
    error_message = "dr_failover_function_sku must be one of: Y1 (Consumption), EP1/EP2/EP3 (Premium), B1/B2/B3 (Basic), S1/S2/S3 (Standard), P1v2/P2v2/P3v2 (Premium v2)"
  }
}
variable "traffic_manager_health_check_interval" {
  description = "Interval between Traffic Manager health check probes in seconds. Minimum: 10. Lower = faster detection but more probe traffic."
  type        = number
  default     = 30

  validation {
    condition     = var.traffic_manager_health_check_interval >= 10 && var.traffic_manager_health_check_interval <= 300
    error_message = "traffic_manager_health_check_interval must be between 10 and 300 seconds."
  }
}

variable "traffic_manager_health_check_timeout" {
  description = "Timeout for Traffic Manager health check probes in seconds. Must be less than interval."
  type        = number
  default     = 10

  validation {
    condition     = var.traffic_manager_health_check_timeout >= 5 && var.traffic_manager_health_check_timeout <= 60
    error_message = "traffic_manager_health_check_timeout must be between 5 and 60 seconds."
  }
}

variable "traffic_manager_tolerated_failures" {
  description = "Number of consecutive probe failures before marking endpoint unhealthy. Lower = faster detection but more sensitive to transient issues."
  type        = number
  default     = 3

  validation {
    condition     = var.traffic_manager_tolerated_failures >= 0 && var.traffic_manager_tolerated_failures <= 10
    error_message = "traffic_manager_tolerated_failures must be between 0 and 10."
  }
}

# =============================================================================
# Additional DNS Configuration Variables
# =============================================================================

variable "primary_logscale_hostname" {
  description = "Hostname for the primary cluster direct access (e.g., 'logscale-primary' creates logscale-primary.example.com)."
  type        = string
  default     = "logscale-primary"
}

variable "secondary_logscale_hostname" {
  description = "Hostname for the secondary cluster direct access (e.g., 'logscale-secondary' creates logscale-secondary.example.com)."
  type        = string
  default     = "logscale-secondary"
}

# =============================================================================
# Component Version Variables
# =============================================================================

variable "logscale_image_version" {
  description = "LogScale container image version. Must match across DR pairs for compatibility."
  type        = string
  default     = "1.210.0"
}

variable "humio_operator_version" {
  description = "Humio operator version."
  type        = string
  default     = "0.32.0"
}

variable "humio_operator_chart_version" {
  description = "Humio operator Helm chart version."
  type        = string
  default     = "0.32.0"
}

variable "cm_version" {
  description = "cert-manager version."
  type        = string
  default     = "v1.15.1"
}

variable "strimzi_operator_version" {
  description = "Strimzi Kafka operator version."
  type        = string
  default     = "0.48.0"
}

variable "strimzi_operator_chart_version" {
  description = "Strimzi Kafka operator Helm chart version."
  type        = string
  default     = "0.48.0"
}

variable "topo_lvm_chart_version" {
  description = "TopoLVM Helm chart version for local volume provisioning."
  type        = string
  default     = "15.5.2"
}

variable "humio_operator_extra_values" {
  description = "Additional Helm values to pass to the Humio operator chart."
  type        = map(string)
  default     = {}
}

# --- Gateway API (Azure Application Gateway for Containers) ---

variable "gateway_api_version" {
  description = "Gateway API CRD version. Set to null when the platform addon manages CRDs (e.g., AKS ALB addon)."
  type        = string
  default     = null
}

variable "gateway_class_name" {
  description = "Gateway class name for the gateway controller."
  type        = string
  default     = "azure-alb-external"
}

variable "extra_gateway_annotations" {
  description = "Extra annotations for the Gateway resource."
  type        = map(any)
  default     = {}
}

variable "deploy_gateway_api" {
  description = "Whether to deploy Gateway API resources."
  type        = bool
  default     = true
}

variable "agc_subnet_address_prefix" {
  description = "Address prefix for the AGC (Application Gateway for Containers) subnet. Must have at least 250 IPs (/24 or larger)."
  type        = string
  default     = "172.16.8.0/24"
}
