# =============================================================================
# DR Failover Function Module Outputs
# =============================================================================

output "function_app_id" {
  description = "Function App resource ID"
  value       = azurerm_linux_function_app.dr_failover.id
}

output "function_app_name" {
  description = "Function App name"
  value       = azurerm_linux_function_app.dr_failover.name
}

output "function_url" {
  description = "URL of the DR failover trigger function (without auth key - use function_url_with_key for authenticated calls)"
  value       = "https://${azurerm_linux_function_app.dr_failover.default_hostname}/api/dr_failover_trigger"
}

output "function_url_with_key" {
  description = "URL of the DR failover trigger function with authentication key (use for testing)"
  value       = local.function_trigger_url_with_key
  sensitive   = true
}

output "function_default_key" {
  description = "Default function key for authenticating HTTP trigger calls"
  value       = data.azurerm_function_app_host_keys.dr_failover.default_function_key
  sensitive   = true
}

output "function_principal_id" {
  description = "Managed identity principal ID of the Function App"
  value       = azurerm_linux_function_app.dr_failover.identity[0].principal_id
}

output "action_group_id" {
  description = "Action Group resource ID"
  value       = azurerm_monitor_action_group.dr_failover.id
}

output "alert_id" {
  description = "Metric Alert resource ID"
  value       = azurerm_monitor_metric_alert.primary_unhealthy.id
}

output "alert_name" {
  description = "Metric Alert name for DR failover"
  value       = azurerm_monitor_metric_alert.primary_unhealthy.name
}

output "function_outbound_ip_addresses" {
  description = "List of outbound IP addresses used by the Function App. Include these in AKS authorized_ip_ranges."
  value       = split(",", azurerm_linux_function_app.dr_failover.possible_outbound_ip_addresses)
}

output "function_outbound_ip_cidrs" {
  description = "List of outbound IP addresses in CIDR format for AKS authorized_ip_ranges."
  value       = [for ip in split(",", azurerm_linux_function_app.dr_failover.possible_outbound_ip_addresses) : "${ip}/32"]
}

output "application_insights_connection_string" {
  description = "Application Insights connection string for monitoring"
  value       = azurerm_application_insights.dr_function.connection_string
  sensitive   = true
}

output "application_insights_instrumentation_key" {
  description = "Application Insights instrumentation key"
  value       = azurerm_application_insights.dr_function.instrumentation_key
  sensitive   = true
}
