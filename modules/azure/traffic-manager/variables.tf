variable "name_prefix" {
  description = "Resource name prefix for Traffic Manager resources"
  type        = string
}

variable "resource_group_name" {
  description = "Resource group name for Traffic Manager resources"
  type        = string
}

variable "location" {
  description = "Azure region for Traffic Manager profile (note: Traffic Manager is global)"
  type        = string
}

variable "dns_zone_name" {
  description = "Azure DNS zone name for the CNAME record (used for Traffic Manager host header)"
  type        = string
}

variable "dns_zone_resource_group" {
  description = "Resource group containing the Azure DNS zone. Set to empty string to skip Azure DNS CNAME creation (for external DNS like AWS Route 53)."
  type        = string
  default     = ""
}

variable "create_azure_dns_record" {
  description = "Whether to create the CNAME record in Azure DNS. Set to false when DNS is managed externally (e.g., AWS Route 53)."
  type        = bool
  default     = true
}

variable "global_hostname" {
  description = "Hostname for the global DR FQDN (e.g., 'logscale-dr')"
  type        = string
}

variable "primary_endpoint_target" {
  description = "IP address or FQDN of the primary (active) cluster endpoint (e.g., AGC Gateway FQDN)"
  type        = string
}

variable "secondary_endpoint_target" {
  description = "IP address or FQDN of the secondary (standby) cluster endpoint. Empty string to skip."
  type        = string
  default     = ""
}

variable "health_check_path" {
  description = "Path for health check probes"
  type        = string
  default     = "/api/v1/status"
}

variable "health_check_protocol" {
  description = "Protocol for health check probes"
  type        = string
  default     = "HTTPS"
}

variable "health_check_port" {
  description = "Port for health check probes"
  type        = number
  default     = 443
}

variable "health_check_interval_seconds" {
  description = "Interval between health check probes in seconds"
  type        = number
  default     = 30
}

variable "health_check_timeout_seconds" {
  description = "Timeout for health check probes in seconds"
  type        = number
  default     = 10
}

variable "health_check_tolerated_failures" {
  description = "Number of consecutive failures before marking endpoint unhealthy"
  type        = number
  default     = 3
}

variable "tags" {
  description = "Tags to apply to all resources"
  type        = map(string)
  default     = {}
}
