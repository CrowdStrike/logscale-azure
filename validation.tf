# =============================================================================
# WORKSPACE-TFVARS GUARDRAIL
# Blocks execution if workspace_name in tfvars doesn't match terraform.workspace
# =============================================================================

resource "terraform_data" "workspace_guardrail" {
  lifecycle {
    precondition {
      condition     = var.workspace_name == "" || var.workspace_name == terraform.workspace
      error_message = <<-EOT

        WORKSPACE MISMATCH - EXECUTION BLOCKED

        Current workspace: '${terraform.workspace}'
        tfvars workspace:  '${var.workspace_name}'

        Fix: terraform workspace select ${var.workspace_name}
             OR use the correct tfvars file for '${terraform.workspace}' workspace

      EOT
    }
  }
}

# =============================================================================
# DR CONFIGURATION VALIDATIONS
# =============================================================================

# Validate DR mode and routing configuration
check "dr_routing_requires_dr_mode" {
  assert {
    condition     = var.dr_use_dedicated_routing == false ? var.dr != "" : true
    error_message = "dr_use_dedicated_routing=false can only be set when dr='standby' or dr='active'. Non-DR clusters always use dedicated routing."
  }
}

# Validate that standby clusters have remote state configured
check "standby_requires_remote_state" {
  assert {
    condition     = var.dr == "standby" ? var.primary_remote_state_config != null : true
    error_message = "primary_remote_state_config is required when dr = 'standby' to synchronize encryption keys from the primary cluster."
  }
}

# Validate that active clusters managing Traffic Manager have the required configuration
check "traffic_manager_requires_active_mode" {
  assert {
    condition     = var.manage_traffic_manager ? var.dr == "active" : true
    error_message = "manage_traffic_manager can only be true when dr = 'active'. Only the active cluster should manage Traffic Manager."
  }
}

# Validate that Traffic Manager has zone configuration when enabled
check "traffic_manager_requires_zone_config" {
  assert {
    condition     = var.manage_traffic_manager ? var.traffic_manager_dns_zone_name != "" : true
    error_message = "When manage_traffic_manager = true, traffic_manager_dns_zone_name must be set to a non-empty value (used for Traffic Manager host header)."
  }
}

# Validate that Azure DNS record creation has resource group when enabled
check "traffic_manager_dns_record_requires_resource_group" {
  assert {
    condition     = var.traffic_manager_create_dns_record ? var.traffic_manager_dns_zone_resource_group != "" : true
    error_message = "When traffic_manager_create_dns_record = true, traffic_manager_dns_zone_resource_group must be set to the resource group containing the Azure DNS zone."
  }
}

# =============================================================================
# NETWORK SECURITY VALIDATIONS
# =============================================================================

# Warn if Kubernetes API is exposed to 0.0.0.0/0
check "kubeapi_no_wildcard" {
  assert {
    condition     = !contains(var.ip_ranges_allowed_to_kubeapi, "0.0.0.0/0")
    error_message = "WARNING: 0.0.0.0/0 in ip_ranges_allowed_to_kubeapi exposes Kubernetes API to the internet. Consider restricting to specific CIDRs."
  }
}
