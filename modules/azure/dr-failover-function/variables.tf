variable "name_prefix" {
  description = "Resource name prefix for Function App resources"
  type        = string
}

variable "resource_group_name" {
  description = "Resource group name for Function App resources"
  type        = string
}

variable "location" {
  description = "Azure region for Function App resources"
  type        = string
}

variable "function_app_location" {
  description = "Azure region for Function App (overrides location if set, useful for quota constraints)"
  type        = string
  default     = null
}

variable "aks_cluster_name" {
  description = "Name of the AKS cluster to manage"
  type        = string
}

variable "aks_resource_group" {
  description = "Resource group containing the AKS cluster"
  type        = string
}

variable "operator_namespace" {
  description = "Kubernetes namespace where humio-operator is deployed"
  type        = string
  default     = "logging"
}

variable "pre_failover_failure_seconds" {
  description = "Seconds of continuous failure before triggering failover"
  type        = number
  default     = 180
}

variable "cooldown_seconds" {
  description = "Cooldown period after failover before another can trigger"
  type        = number
  default     = 300
}

variable "max_retries" {
  description = "Maximum retry attempts for failover operation"
  type        = number
  default     = 3
}

variable "primary_traffic_manager_endpoint_id" {
  description = "Resource ID of the primary Traffic Manager endpoint to monitor"
  type        = string
}

variable "tags" {
  description = "Tags to apply to all resources"
  type        = map(string)
  default     = {}
}

variable "humiocluster_name" {
  description = "Name of the HumioCluster CR (used for TLS secret cleanup during failover)"
  type        = string
  default     = ""
}

variable "function_app_sku" {
  description = "SKU for the Function App Service Plan. Use 'Y1' for Consumption (cheapest), 'EP1' for Premium, 'B1' for Basic (if Consumption/Premium quota unavailable)"
  type        = string
  default     = "Y1"

  validation {
    condition     = contains(["Y1", "EP1", "EP2", "EP3", "B1", "B2", "B3", "S1", "S2", "S3", "P1v2", "P2v2", "P3v2"], var.function_app_sku)
    error_message = "function_app_sku must be one of: Y1 (Consumption), EP1/EP2/EP3 (Premium), B1/B2/B3 (Basic), S1/S2/S3 (Standard), P1v2/P2v2/P3v2 (Premium v2)"
  }
}

variable "secondary_endpoint_target" {
  description = "IP address or FQDN of the secondary (standby) cluster endpoint for Traffic Manager registration"
  type        = string
}

variable "scm_allowed_ip_ranges" {
  description = "IP CIDR ranges allowed to deploy to the Function App SCM endpoint. Required for Terraform zip_deploy_file to publish from a local machine."
  type        = list(string)
  default     = []
}

variable "virtual_network_subnet_id" {
  description = "Subnet ID for VNet integration. When set, all outbound traffic routes through this subnet and its NAT gateway, providing a deterministic outbound IP for AKS API server access."
  type        = string
  default     = null
}
