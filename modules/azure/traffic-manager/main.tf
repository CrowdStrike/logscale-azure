# Traffic Manager Profile with Priority (failover) routing
resource "azurerm_traffic_manager_profile" "dr" {
  name                   = "${var.name_prefix}-dr-tm"
  resource_group_name    = var.resource_group_name
  traffic_routing_method = "Priority"

  dns_config {
    relative_name = var.global_hostname
    ttl           = 60
  }

  monitor_config {
    protocol                     = var.health_check_protocol
    port                         = var.health_check_port
    path                         = var.health_check_path
    interval_in_seconds          = var.health_check_interval_seconds
    timeout_in_seconds           = var.health_check_timeout_seconds
    tolerated_number_of_failures = var.health_check_tolerated_failures
  }

  tags = var.tags
}

# Primary endpoint (active cluster) - Priority 1 (highest)
# count guard: AGC gateway FQDN is empty on first deploy; populates on re-apply once gateway is programmed
resource "azurerm_traffic_manager_external_endpoint" "primary" {
  count = var.primary_endpoint_target != "" ? 1 : 0

  name       = "${var.name_prefix}-primary"
  profile_id = azurerm_traffic_manager_profile.dr.id
  target     = var.primary_endpoint_target
  priority   = 1
  enabled    = true
}

# Secondary endpoint (standby cluster) - Priority 2 (failover target)
# Only created when secondary_endpoint_ip is provided
resource "azurerm_traffic_manager_external_endpoint" "secondary" {
  count = var.secondary_endpoint_target != "" ? 1 : 0

  name       = "${var.name_prefix}-secondary"
  profile_id = azurerm_traffic_manager_profile.dr.id
  target     = var.secondary_endpoint_target
  priority   = 2
  enabled    = true
}

# CNAME record in Azure DNS zone pointing to Traffic Manager
# Only created when create_azure_dns_record is true and dns_zone_resource_group is provided
# Skip this when DNS is managed externally (e.g., AWS Route 53)
resource "azurerm_dns_cname_record" "global_dr" {
  count = var.create_azure_dns_record && var.dns_zone_resource_group != "" ? 1 : 0

  name                = var.global_hostname
  zone_name           = var.dns_zone_name
  resource_group_name = var.dns_zone_resource_group
  ttl                 = 60
  record              = azurerm_traffic_manager_profile.dr.fqdn

  tags = var.tags
}
