# =============================================================================
# Data Sources
# =============================================================================

# AGC Gateway FQDN — read from Kubernetes Gateway status via kubectl.
# Returns "" on first deploy (Gateway not yet created); populates on subsequent
# applies once the gateway is programmed by the AGC controller.
# The README instructs operators to wait for gateway Programmed=True before
# running the final full apply, ensuring this script returns the FQDN.
data "external" "agc_gateway_fqdn" {
  program = [
    "bash", "${path.module}/scripts/get-gateway-fqdn.sh",
    module.azure-kubernetes.kubeconfig_path,
    var.logscale_cluster_k8s_namespace_name,
    "${module.azure-kubernetes.k8s_cluster_name}-gateway"
  ]
}

locals {
  agc_gateway_fqdn = data.external.agc_gateway_fqdn.result.fqdn
}

# Primary cluster outputs for secondary (standby) deployments
data "terraform_remote_state" "primary" {
  count = var.primary_remote_state_config != null ? 1 : 0

  backend   = var.primary_remote_state_config.backend
  workspace = var.primary_remote_state_config.workspace
  config    = var.primary_remote_state_config.config
}

# Secondary cluster outputs for primary (active) storage firewall merging
data "terraform_remote_state" "secondary" {
  count = var.dr == "active" && var.secondary_remote_state_config != null ? 1 : 0

  backend   = var.secondary_remote_state_config.backend
  workspace = var.secondary_remote_state_config.workspace
  config    = var.secondary_remote_state_config.config
}

# Live read of primary storage firewall via Azure API (standby only).
# Eliminates stale remote state — secondary always sees primary's actual firewall.
data "azapi_resource" "primary_storage_firewall" {
  count = var.dr == "standby" && local.primary_storage_account_id != "" ? 1 : 0

  type        = "Microsoft.Storage/storageAccounts@2023-01-01"
  resource_id = local.primary_storage_account_id

  response_export_values = [
    "properties.networkAcls.ipRules",
    "properties.networkAcls.virtualNetworkRules",
  ]
}

# Live read of secondary storage firewall via Azure API (active/primary only).
# Used to merge primary IPs/subnets into secondary firewall for reverse recovery.
data "azapi_resource" "secondary_storage_firewall" {
  count = var.dr == "active" && local.secondary_storage_account_id != "" ? 1 : 0

  type        = "Microsoft.Storage/storageAccounts@2023-01-01"
  resource_id = local.secondary_storage_account_id

  response_export_values = [
    "properties.networkAcls.ipRules",
    "properties.networkAcls.virtualNetworkRules",
  ]
}

# Resolve AKS outbound IP resource IDs to IP addresses.
# Lives at root level so -target=module.azure-kubernetes skips this on initial creation.
data "azurerm_public_ip" "aks_outbound" {
  for_each = {
    for ip_id in module.azure-kubernetes.effective_outbound_ips :
    ip_id => {
      name                = reverse(split("/", ip_id))[0]
      resource_group_name = regex("resourceGroups/([^/]+)", ip_id)[0]
    }
  }

  name                = each.value.name
  resource_group_name = each.value.resource_group_name
}

locals {
  # Resolved AKS outbound IP addresses
  aks_outbound_ip_addresses = [
    for pip in data.azurerm_public_ip.aks_outbound :
    pip.ip_address
  ]

  # ---------------------------------------------------------------------------
  # Secondary-side: live Azure API read of primary storage firewall
  # ---------------------------------------------------------------------------

  # Current IP rules from primary storage account (live, not from remote state)
  primary_live_ip_rules = var.dr == "standby" && local.primary_storage_account_id != "" ? [
    for rule in try(data.azapi_resource.primary_storage_firewall[0].output.properties.networkAcls.ipRules, []) :
    rule.value
  ] : []

  # Current VNet rules from primary storage account (live)
  primary_live_vnet_rules = var.dr == "standby" && local.primary_storage_account_id != "" ? [
    for rule in try(data.azapi_resource.primary_storage_firewall[0].output.properties.networkAcls.virtualNetworkRules, []) :
    rule.id
  ] : []

  # Merged: primary's live IPs + secondary's AKS outbound IPs
  merged_storage_ip_rules = var.dr == "standby" ? distinct(concat(
    local.primary_live_ip_rules,
    local.aks_outbound_ip_addresses
  )) : []

  # Secondary subnets needing storage access
  local_storage_access_subnet_ids = compact([
    module.azure-core.logscale_digest_nodes_subnet_id,
    module.azure-core.logscale_ingest_nodes_subnet_id,
    module.azure-core.logscale_ui_nodes_subnet_id,
  ])

  # Merged: primary's live VNet rules + secondary's subnets
  merged_storage_vnet_rules = var.dr == "standby" ? distinct(concat(
    local.primary_live_vnet_rules,
    local.local_storage_access_subnet_ids
  )) : []

  # ---------------------------------------------------------------------------
  # Primary-side: secondary AKS IPs/subnets via remote state
  # IPs/subnets come from remote state (not live API) because the secondary
  # cluster's AKS resource is not accessible to the primary workspace.
  # ---------------------------------------------------------------------------

  secondary_aks_outbound_ips = try(
    data.terraform_remote_state.secondary[0].outputs.aks_effective_outbound_ips,
    []
  )

  secondary_storage_access_subnet_ids = try(
    data.terraform_remote_state.secondary[0].outputs.dr_storage_access_subnet_ids,
    []
  )

  # Primary storage IP rules: tfvars IPs + secondary AKS outbound IPs
  primary_merged_storage_ip_rules = var.dr == "active" ? distinct(concat(
    var.ip_ranges_allowed_storage_account_access,
    local.secondary_aks_outbound_ips
  )) : var.ip_ranges_allowed_storage_account_access

  # Primary storage VNet rules: local subnets + secondary subnets
  primary_merged_storage_vnet_rules = var.dr == "active" ? distinct(concat(
    local.subnets_allowed_storage_account_access,
    local.secondary_storage_access_subnet_ids
  )) : local.subnets_allowed_storage_account_access

  # ---------------------------------------------------------------------------
  # Primary-side: merge primary IPs/subnets into secondary storage firewall
  # Mirrors the secondary-side logic above, enabling reverse recovery.
  # ---------------------------------------------------------------------------

  # Current IP rules from secondary storage account (live)
  secondary_live_ip_rules = var.dr == "active" && local.secondary_storage_account_id != "" ? [
    for rule in try(data.azapi_resource.secondary_storage_firewall[0].output.properties.networkAcls.ipRules, []) :
    rule.value
  ] : []

  # Current VNet rules from secondary storage account (live)
  secondary_live_vnet_rules = var.dr == "active" && local.secondary_storage_account_id != "" ? [
    for rule in try(data.azapi_resource.secondary_storage_firewall[0].output.properties.networkAcls.virtualNetworkRules, []) :
    rule.id
  ] : []

  # Merged: secondary's live IPs + primary's AKS outbound IPs
  secondary_merged_storage_ip_rules = var.dr == "active" ? distinct(concat(
    local.secondary_live_ip_rules,
    local.aks_outbound_ip_addresses
  )) : []

  # Merged: secondary's live VNet rules + primary's subnets
  secondary_merged_storage_vnet_rules = var.dr == "active" ? distinct(concat(
    local.secondary_live_vnet_rules,
    local.local_storage_access_subnet_ids
  )) : []
}

# Secondary patches primary storage firewall with merged IPs and subnets.
# Uses live Azure API read so admin IPs from primary are never dropped.
resource "azapi_update_resource" "primary_storage_firewall_for_dr" {
  count = var.dr == "standby" && local.primary_storage_account_id != "" ? 1 : 0

  type        = "Microsoft.Storage/storageAccounts@2023-01-01"
  resource_id = local.primary_storage_account_id

  body = {
    properties = {
      networkAcls = {
        ipRules = [
          for ip in local.merged_storage_ip_rules : {
            value  = ip
            action = "Allow"
          }
        ]
        virtualNetworkRules = [
          for subnet_id in local.merged_storage_vnet_rules : {
            id     = subnet_id
            action = "Allow"
          }
        ]
      }
    }
  }

  depends_on = [module.azure-core]
}

# Primary patches secondary storage firewall with merged IPs and subnets.
# Enables reverse recovery: primary can read secondary's global snapshot during failback.
resource "azapi_update_resource" "secondary_storage_firewall_for_dr" {
  count = var.dr == "active" && local.secondary_storage_account_id != "" ? 1 : 0

  type        = "Microsoft.Storage/storageAccounts@2023-01-01"
  resource_id = local.secondary_storage_account_id

  body = {
    properties = {
      networkAcls = {
        ipRules = [
          for ip in local.secondary_merged_storage_ip_rules : {
            value  = ip
            action = "Allow"
          }
        ]
        virtualNetworkRules = [
          for subnet_id in local.secondary_merged_storage_vnet_rules : {
            id     = subnet_id
            action = "Allow"
          }
        ]
      }
    }
  }

  depends_on = [module.azure-core]
}
