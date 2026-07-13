output "traffic_manager_profile_id" {
  description = "Traffic Manager profile resource ID"
  value       = azurerm_traffic_manager_profile.dr.id
}

output "traffic_manager_fqdn" {
  description = "Traffic Manager profile FQDN"
  value       = azurerm_traffic_manager_profile.dr.fqdn
}

output "global_dr_fqdn" {
  description = "Global DR FQDN (user-facing)"
  value       = "${var.global_hostname}.${var.dns_zone_name}"
}

output "primary_endpoint_id" {
  description = "Primary endpoint resource ID (for failover function alerts), null if not yet created"
  value       = try(azurerm_traffic_manager_external_endpoint.primary[0].id, null)
}

output "secondary_endpoint_id" {
  description = "Secondary endpoint resource ID (null if not created)"
  value       = try(azurerm_traffic_manager_external_endpoint.secondary[0].id, null)
}
