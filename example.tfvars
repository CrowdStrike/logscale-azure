# ============================================================================
# LogScale Azure v2 - Terraform Configuration Example
# ============================================================================
# Copy this file to terraform.tfvars and customize for your environment

# ============================================================================
# REQUIRED CONFIGURATION
# ============================================================================

# Your Azure subscription ID (REQUIRED)
azure_subscription_id = "my-azure-subscription-id"

# Azure Environment - usually "public" unless using specialized clouds
# Options: public, usgovernment, german, china
azure_environment = "public"

# Azure Region - Choose based on data residency, latency, and compliance needs
# Supported regions: eastus, westus, centralus, eastus2, westus2, northeurope
azure_resource_group_region = "centralus"

# Resource name prefix (max 8 characters, alphanumeric only)
# Used in naming all Azure resources. Choose carefully - changing requires redeployment
resource_name_prefix = "log"

# SSH public key file path for node access (REQUIRED for troubleshooting)
# Generate with: ssh-keygen -t rsa -b 4096 -C "logscale-azure-key"
# Must be a file path (inline key content is not supported):
admin_ssh_pubkey = "~/.ssh/id_rsa.pub"

# LogScale license key (REQUIRED)
# Obtain from your CrowdStrike/Humio representative
logscale_license = "your-logscale-license-key"

# Certificate issuer email (REQUIRED for Let's Encrypt certificates)
cert_issuer_email = "your-email@example.com"

# ============================================================================
# CLUSTER CONFIGURATION
# ============================================================================

# Cluster type - Determines node pool configuration
# basic: System + LogScale digest nodes (development/testing)
# ingress: Adds dedicated ingress nodes (recommended)
# dedicated-ui: Adds dedicated UI nodes (production)
# advanced: Full deployment with separate ingest nodes (enterprise production)
logscale_cluster_type = "basic"

# Cluster size - Pre-configured sizing templates
# xsmall: Development/testing (minimal resources)
# small: Small production workloads
# medium: Standard production workloads
# large: High-volume production workloads
# xlarge: Enterprise/high-scale production
logscale_cluster_size = "xsmall"

# ============================================================================
# SECURITY CONFIGURATION
# ============================================================================

# IP Ranges allowed to access the Kubernetes API (CRITICAL SECURITY SETTING)
# For production: Use your corporate network ranges only
# For development: Can include your public IP for testing
# Example: ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"] for private networks
ip_ranges_allowed_to_kubeapi = ["192.168.3.32/32", "192.168.4.1/32"]

# IP ranges allowed to access LogScale UI/Ingestion endpoint
# Set to internal networks for enterprise security
# Leave empty [] to allow access from any IP (not recommended for production)
ip_ranges_allowed_https = ["192.168.1.0/24"]

# IP ranges allowed to access Azure Key Vault (CRITICAL SECURITY SETTING)
# Should match or be more restrictive than kubeapi ranges
# Key Vault contains encryption keys and storage credentials
ip_ranges_allowed_kv_access = ["192.168.3.32/32", "192.168.4.1/32"]

# Private cluster configuration (ENTERPRISE RECOMMENDED)
# true: Kubernetes API only accessible from private networks (requires VPN/ExpressRoute)
# false: API accessible from internet (restricted by ip_ranges_allowed_to_kubeapi)
kubernetes_private_cluster_enabled = false

# Internal load balancer only (ENTERPRISE RECOMMENDED)
# true: LogScale accessible only from internal networks (requires VPN/ExpressRoute)
# false: External load balancer with public IP (restricted by ip_ranges_allowed_https)
# logscale_lb_internal_only              = false  # Uncomment and set to true for enterprise

# ============================================================================
# OPERATIONAL CONFIGURATION
# ============================================================================

# Resource tagging for cost allocation and management
# Customize based on your organization's tagging strategy
tags = {
  managedBy     = "terraform"
  environment   = "dev"         # dev/test/staging/prod
  resourceOwner = "myteam"      # Team or department
  costCenter    = "engineering" # For cost allocation
  project       = "logscale"    # Project name
}

# Key Vault secret expiration (ENTERPRISE: Set to true for compliance)
# true: Secrets expire automatically, requiring periodic rotation
# false: Secrets persist indefinitely (easier management, lower security)
set_kv_expiration_dates = true

# ============================================================================
# HIGH AVAILABILITY CONFIGURATION
# ============================================================================

# Availability zones for multi-zone deployment (ENTERPRISE RECOMMENDED)
# Spreads node pools across zones for high availability
# Not available in all regions - check Azure documentation
azure_availability_zones = [1, 2, 3]

# Storage replication for data durability
# LRS: Local redundant (single datacenter)
# ZRS: Zone redundant (multiple zones, same region)
# GRS: Geo redundant (multiple regions)
# GZRS: Geo-zone redundant (multiple zones and regions) - RECOMMENDED for enterprise
# logscale_account_replication          = "LRS"  # Uncomment and set to "GZRS" for enterprise

# ============================================================================
# KAFKA CONFIGURATION
# ============================================================================

# Provision Kafka nodes for log streaming (recommended unless using external Kafka)
# true: Deploy Strimzi Kafka nodes in the cluster
# false: Use external Kafka cluster (requires separate configuration)
provision_kafka_servers = true

# ============================================================================
# MAINTENANCE WINDOWS
# ============================================================================
# Configure maintenance windows for automated updates
# Times are in UTC - adjust for your timezone and business requirements

# Kubernetes version auto-upgrade schedule
# Occurs monthly on the third Saturday - adjust for your maintenance schedule
k8s_maintenance_window_auto_upgrade = {
  frequency   = "RelativeMonthly"
  interval    = 1
  duration    = 8          # Hours
  day_of_week = "Saturday" # Day of week
  week_index  = "Third"    # First/Second/Third/Fourth/Last
  utc_offset  = "+00:00"   # Adjust for your timezone
  start_time  = "01:00"    # 24-hour format
}

# Node OS patching schedule
# Occurs every 2 weeks on Sunday - adjust for your patching cycle
k8s_maintenance_window_node_os = {
  frequency   = "Weekly"
  interval    = 2 # Every 2 weeks
  duration    = 6 # Hours
  day_of_week = "Sunday"
  utc_offset  = "+00:00" # Adjust for your timezone
  start_time  = "01:00"  # 24-hour format
}

# General maintenance window - for other operations
# Define when Azure can perform other maintenance tasks
k8s_general_maintenance_windows = [
  {
    day   = "Saturday"
    hours = [2, 3, 4] # Hours in UTC
  },
  {
    day   = "Sunday"
    hours = [2, 3, 4] # Hours in UTC
  }
]

# Custom Key Vault retention (7-90 days, enterprise compliance)
# kv_soft_delete_retention_days         = 90

# ============================================================================
# DISASTER RECOVERY (DR) CONFIGURATION
# ============================================================================
# LogScale supports active/standby DR across Azure regions. The standby cluster
# reads the primary's global snapshot from Azure Blob Storage, enabling rapid
# failover with minimal data loss.
#
# DR Architecture:
# - Primary (dr="active"): Production cluster, manages global DNS
# - Secondary (dr="standby"): Minimal footprint, scales up on failover
# - Encryption keys are synchronized via Terraform remote state or existing_storage_encryption_key variable
# - Azure Traffic Manager provides DNS-based failover routing
# - Azure Function automates operator scaling on health check failure
#
# Authentication:
# - Azure Workload Identity (automatic, no additional configuration required)
# - Storage access via Azure AD tokens, no static keys stored

# DR mode: "" (disabled, default), "active" (primary), or "standby" (secondary)
# dr = ""


# Remote state configuration (set on SECONDARY to fetch primary outputs)
# primary_remote_state_config = {
#   backend   = "azurerm"
#   workspace = "primary"
#   config = {
#     resource_group_name  = "terraform-state-rg"
#     storage_account_name = "tfstatestorage"
#     container_name       = "tfstate"
#     key                  = "logscale-azure.tfstate"
#   }
# }

# Recovery hint variables (fallback if remote state unavailable)
# Variable names match LogScale Config.scala: AZURE_RECOVER_FROM_{CONFIG_KEY}
# azure_recover_from_accountname    = ""  # Primary storage account name
# azure_recover_from_bucket         = ""  # Primary container name
# azure_recover_from_replace_region = ""  # Format: "primary-region/secondary-region"
# azure_recover_from_replace_bucket = ""  # Format: "primary-container/secondary-container"

# Encryption key for DR (set on SECONDARY to match primary's key)
# Export from primary: terraform output -raw storage_encryption_key > /tmp/key.txt
# Set here or let it be auto-populated from remote state
# existing_storage_encryption_key = ""

# Global DNS configuration (typically set only on PRIMARY)
# manage_traffic_manager              = false
# global_logscale_hostname            = "logscale-dr"
# traffic_manager_dns_zone_name       = ""
# traffic_manager_dns_zone_resource_group = ""  # Leave empty when DNS managed externally (e.g., AWS Route 53)
# traffic_manager_create_dns_record   = false  # Set true only if DNS zone is in Azure

# Failover function configuration (deployed on STANDBY only)
# dr-failover-function_enabled                  = true
# dr-failover-function_pre_failover_failure_seconds = 180  # Seconds of failure before failover (0 for testing)
# dr-failover-function_cooldown_seconds         = 300      # Cooldown between failovers
# dr-failover-function_max_retries              = 3        # Retry attempts for K8s API calls

# ============================================================================
# VALIDATION NOTES
# ============================================================================
# Before applying:
# 1. Verify azure_subscription_id is correct
# 2. Ensure chosen region supports all required services
# 3. Check Azure quotas for VM cores and other resources
# 4. Validate IP ranges don't conflict with Azure networking
# 5. Review maintenance windows for your timezone
# 6. For enterprise: Consider enabling private cluster and internal LB
# 7. For DR: Review DR_DEPLOYMENT_GUIDE.md for setup procedures
#
# Azure Workload Identity:
# - Storage authentication uses Azure AD Workload Identity (automatic)
# - No static storage account keys are stored
# - LogScale pods authenticate via federated identity credentials
# - Encryption key is managed via Kubernetes secret (pre-install module)
