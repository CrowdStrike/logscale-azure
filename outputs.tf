


output "k8s_configuration_command" {
  description = "Run this command after building the kubernetes cluster to set your local kube config"
  value       = "az aks get-credentials --resource-group ${local.resource_name_prefix}-rg --name aks-${local.resource_name_prefix}"
}

# Kubernetes information
output "k8s_cluster_context" {
  value = try(module.azure-kubernetes.k8s_cluster_name, null)
}

output "k8s_cluster_name" {
  value = try(module.azure-kubernetes.k8s_cluster_name, null)
}

output "kubeconfig_path" {
  description = "Absolute path to the cluster-specific kubeconfig file."
  value       = module.azure-kubernetes.kubeconfig_path
}

output "logscale_cluster_type" {
  value = var.logscale_cluster_type
}

output "logscale_cluster_size" {
  value = var.logscale_cluster_size
}

output "logscale_public_fqdn" {
  value       = try(module.azure-core.ingress-pub-fqdn, null)
  description = "Public FQDN for access to logscale environment via Azure LB, when public access is enabled"
}

output "controller_service_loadBalancerIP" {
  value       = try(module.azure-core.ingress-pub-ip, null)
  description = "Public IP address for access to logscale environment via Azure LB, when public access is enabled"
}

output "azure-load-balancer-resource-group" {
  value = try(module.azure-core.resource_group_name, null)
}

output "azure-pip-name" {
  value = try(module.azure-core.ingress-pub-pip-name, null)
}

output "azure-dns-label-name" {
  value = try(module.azure-core.ingress-pup-pip-domain-name-label, null)
}

output "agc_gateway_fqdn" {
  description = "AGC Gateway FQDN for per-cluster direct access"
  value       = local.agc_gateway_fqdn
}

output "AZURE_STORAGE_ACCOUNTNAME" {
  value = module.logscale-storage-account.storage_acct_name
}
output "AZURE_STORAGE_BUCKET" {
  value = module.logscale-storage-account.storage_acct_container_name
}
output "AZURE_STORAGE_ENDPOINT_BASE" {
  value = module.logscale-storage-account.storage_acct_blob_endpoint
}

output "AZURE_STORAGE_OBJECT_KEY_PREFIX" {
  value       = local.resource_name_prefix
  description = "Prefix added to resources for unique identification"
}

output "storage_acct_name" {
  description = "Storage account name for DR synchronization"
  value       = module.logscale-storage-account.storage_acct_name
}

output "storage_account_id" {
  description = "Storage account resource ID for DR firewall updates"
  value       = module.logscale-storage-account.storage_acct_id
}

output "storage_acct_container_name" {
  description = "Storage container name for DR synchronization"
  value       = module.logscale-storage-account.storage_acct_container_name
}

output "storage_acct_blob_endpoint" {
  description = "Primary blob endpoint URL for DR recovery"
  value       = module.logscale-storage-account.storage_acct_blob_endpoint
}

output "storage_encryption_key" {
  description = "Storage encryption key for DR synchronization. Export from primary cluster and pass to secondary via existing_storage_encryption_key variable."
  value       = module.pre-install.storage_encryption_key_value
  sensitive   = true
}

output "storage_account_key" {
  description = "Storage account primary access key for DR recovery. Used by secondary cluster for AZURE_RECOVER_FROM_ACCOUNTKEY."
  value       = module.logscale-storage-account.storage_encryption_key
  sensitive   = true
}

output "region" {
  description = "Azure region for this deployment"
  value       = var.azure_resource_group_region
}

output "dr_mode" {
  description = "DR deployment mode (\"\" disabled, active, standby)"
  value       = var.dr
}

# Reverse recovery env vars for failback (primary reads from secondary's snapshot)
# The failback script uses this to temporarily patch the primary HumioCluster.
output "reverse_recovery_envvars" {
  description = "AZURE_RECOVER_FROM_* env vars for reverse recovery during failback. Only populated on primary (dr=active) when secondary_remote_state_config is set."
  value       = local.reverse_recovery_envvars
  sensitive   = true
}

# Traffic Manager outputs (only populated when manage_traffic_manager is true)
output "global_dr_fqdn" {
  description = "Global DR FQDN managed by Traffic Manager"
  value       = var.manage_traffic_manager && var.dr == "active" ? "${var.global_logscale_hostname}.${var.traffic_manager_dns_zone_name}" : null
}

output "traffic_manager_fqdn" {
  description = "Traffic Manager profile FQDN"
  value       = try(module.traffic-manager[0].traffic_manager_fqdn, null)
}

output "traffic_manager_primary_endpoint_id" {
  description = "Traffic Manager primary endpoint ID (for standby failover alerts)"
  value       = try(module.traffic-manager[0].primary_endpoint_id, null)
}

# Ingest LB IP for Traffic Manager endpoint
output "ingest_lb_ip" {
  description = "Ingest load balancer IP address"
  value       = try(module.azure-core.ingress-pub-ip, null)
}

# NAT Gateway public IP for cross-region storage access
output "nat_gw_public_ip" {
  description = "NAT Gateway public IP address. Used by peer cluster to add to storage firewall rules for DR recovery."
  value       = try(module.azure-core.nat_gw_public_ip, null)
}

# AKS effective outbound IPs (pods egress through these, not the NAT gateway)
output "aks_effective_outbound_ips" {
  description = "AKS cluster effective outbound IP addresses. Pods egress through these IPs when outbound type is loadBalancer."
  value       = local.aks_outbound_ip_addresses
}

# Storage account IP rules (informational)
output "storage_ip_rules" {
  description = "IPs allowed to access storage account."
  value       = local.primary_merged_storage_ip_rules
}

# Storage account VNet rules (informational)
output "storage_vnet_rules" {
  description = "Subnet IDs allowed to access storage account."
  value       = module.logscale-storage-account.storage_vnet_rules
}

# AKS cluster managed identity principal ID for cross-region RBAC
output "k8s_cluster_principal_id" {
  description = "AKS cluster managed identity principal ID. Used by peer cluster for cross-region storage RBAC assignment."
  value       = try(module.azure-kubernetes.k8s_cluster_principal_id, null)
}

# Subnet IDs for DR cross-region storage firewall rules
# The secondary cluster needs its subnets added to the primary storage account firewall
output "dr_storage_access_subnet_ids" {
  description = "List of subnet IDs that need access to storage account. Used by peer cluster to add to storage firewall for DR recovery."
  value = compact([
    module.azure-core.logscale_digest_nodes_subnet_id,
    module.azure-core.logscale_ingest_nodes_subnet_id,
    module.azure-core.logscale_ui_nodes_subnet_id,
  ])
}

# DR Failover Function outputs (only populated on standby)
output "dr-failover-function_url" {
  description = "URL of the DR failover Azure Function (standby only)"
  value       = try(module.dr-failover-function[0].function_url, null)
}

output "dr-failover-alert_name" {
  description = "Name of the DR failover metric alert (standby only)"
  value       = try(module.dr-failover-function[0].alert_name, null)
}

output "dr-failover-function_outbound_ip_cidrs" {
  description = "Function App outbound IPs in CIDR format. With VNet integration, the function routes through the NAT gateway instead."
  value       = try(module.dr-failover-function[0].function_outbound_ip_cidrs, null)
}
