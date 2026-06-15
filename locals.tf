# This random string is used as part of resource naming. It can be changed or ignored as necessary.
resource "random_string" "name-modifier" {
  length  = 5
  special = false
  upper   = false
}

locals {

  kv_item_expiration_date = var.set_kv_expiration_dates ? formatdate("YYYY-MM-DD'T'00:00:00'Z'", timeadd(timestamp(), "${(var.azure_keyvault_secret_expiration_days + 1) * 24}h")) : null

  # Render a template of available cluster sizes
  cluster_size_template = jsondecode(templatefile("${path.module}/cluster_size.tpl", {}))

  cluster_size_rendered = {
    for key in keys(local.cluster_size_template) :
    key => local.cluster_size_template[key]
  }

  node_group_definitions = local.cluster_size_rendered[var.logscale_cluster_size]

  resource_name_prefix = "z${random_string.name-modifier.result}-${var.resource_name_prefix}"

  # This is here because the subnets are configurable
  temp_vnet_list                         = [module.azure-core.logscale_digest_nodes_subnet_id, module.azure-core.logscale_ui_nodes_subnet_id, module.azure-core.logscale_ingest_nodes_subnet_id]
  subnets_allowed_storage_account_access = [for entry in local.temp_vnet_list : entry if length(entry) > 0]

  # Secondary (current) storage container name - computed same way as storage module
  # Used for AZURE_RECOVER_FROM_REPLACE_BUCKET to map primary container -> secondary container
  secondary_storage_acct_container_name = replace("${local.resource_name_prefix}-logscalecontainer", "-", "")

  # Primary cluster outputs (from remote state or fallback variables)

  # Encryption key from primary (via remote state or explicit variable)
  primary_encryption_key = try(
    data.terraform_remote_state.primary[0].outputs.storage_encryption_key,
    var.existing_storage_encryption_key != "" ? var.existing_storage_encryption_key : null,
    null
  )

  # Primary storage account details
  # Fallback variable names match LogScale Config.scala BucketConfigKey enum
  primary_storage_acct_name = try(
    data.terraform_remote_state.primary[0].outputs.storage_acct_name,
    var.azure_recover_from_accountname,
    ""
  )

  primary_storage_acct_container_name = try(
    data.terraform_remote_state.primary[0].outputs.storage_acct_container_name,
    var.azure_recover_from_bucket,
    ""
  )

  primary_storage_acct_blob_endpoint = try(
    data.terraform_remote_state.primary[0].outputs.storage_acct_blob_endpoint,
    ""
  )

  # Primary storage object key prefix (required for AZURE_RECOVER_FROM_OBJECT_KEY_PREFIX)
  # This tells the secondary cluster where to find snapshots in the primary bucket
  primary_storage_object_key_prefix = try(
    data.terraform_remote_state.primary[0].outputs.AZURE_STORAGE_OBJECT_KEY_PREFIX,
    var.azure_recover_from_object_key_prefix,
    ""
  )

  # Primary storage account key (for authentication to primary storage account)
  # This is used for AZURE_RECOVER_FROM_ACCOUNTKEY to allow secondary cluster
  # to read the primary bucket during DR recovery
  primary_storage_account_key = try(
    data.terraform_remote_state.primary[0].outputs.storage_account_key,
    var.azure_recover_from_accountkey != "" ? var.azure_recover_from_accountkey : null,
    ""
  )

  primary_region = try(
    data.terraform_remote_state.primary[0].outputs.region,
    ""
  )

  primary_ingest_lb_ip = try(
    data.terraform_remote_state.primary[0].outputs.ingest_lb_ip,
    ""
  )

  # Traffic Manager endpoint ID from primary (needed for failover function alerts)
  primary_traffic_manager_endpoint_id = try(
    data.terraform_remote_state.primary[0].outputs.traffic_manager_primary_endpoint_id,
    ""
  )

  # Extract Traffic Manager profile ID from primary endpoint ID (for standby to add itself)
  traffic_manager_profile_id = local.primary_traffic_manager_endpoint_id != "" ? join("/", slice(split("/", local.primary_traffic_manager_endpoint_id), 0, 9)) : ""

  # Primary storage account ID for secondary to update firewall rules
  primary_storage_account_id = try(
    data.terraform_remote_state.primary[0].outputs.storage_account_id,
    ""
  )

  # Secondary cluster storage details (from remote state, used by primary for reverse recovery)
  secondary_storage_acct_name = try(
    data.terraform_remote_state.secondary[0].outputs.storage_acct_name,
    ""
  )

  secondary_storage_acct_container_name_from_remote = try(
    data.terraform_remote_state.secondary[0].outputs.storage_acct_container_name,
    ""
  )

  secondary_storage_acct_blob_endpoint = try(
    data.terraform_remote_state.secondary[0].outputs.storage_acct_blob_endpoint,
    ""
  )

  secondary_storage_account_key = try(
    data.terraform_remote_state.secondary[0].outputs.storage_account_key,
    ""
  )

  secondary_storage_object_key_prefix = try(
    data.terraform_remote_state.secondary[0].outputs.AZURE_STORAGE_OBJECT_KEY_PREFIX,
    ""
  )

  secondary_encryption_key = try(
    data.terraform_remote_state.secondary[0].outputs.storage_encryption_key,
    ""
  )

  secondary_region = try(
    data.terraform_remote_state.secondary[0].outputs.region,
    ""
  )

  secondary_storage_account_id = try(
    data.terraform_remote_state.secondary[0].outputs.storage_account_id,
    ""
  )

  # =============================================================================
  # DR Validation
  # =============================================================================

  # Validate: standby requires encryption key for DR recovery
  validate_standby_encryption_key = (
    var.dr == "standby" && local.primary_encryption_key == null
    ? tobool("ERROR: Standby deployment requires primary encryption key via remote state or existing_storage_encryption_key variable")
    : true
  )

  # Validate: standby requires storage account key for DR recovery (to read primary bucket)
  validate_standby_storage_account_key = (
    var.dr == "standby" && local.primary_storage_account_key == ""
    ? tobool("ERROR: Standby deployment requires primary storage account key via remote state or azure_recover_from_accountkey variable")
    : true
  )

  # =============================================================================
  # DR Environment Variables for LogScale
  # Variable names match LogScale Config.scala: AZURE_RECOVER_FROM_{CONFIG_KEY}
  # Source: /humio/src/main/scala/com/humio/core/Config.scala lines 1914-1931, 415-452
  # =============================================================================

  # DR recovery environment variables (only set when dr="standby")
  dr_recovery_envvars = var.dr == "standby" ? [
    {
      name  = "AZURE_RECOVER_FROM_BUCKET"
      value = local.primary_storage_acct_container_name
    },
    {
      name  = "AZURE_RECOVER_FROM_ACCOUNTNAME"
      value = local.primary_storage_acct_name
    },
    {
      # AZURE_RECOVER_FROM_ACCOUNTKEY is the storage account key (not the app-level
      # encryption key). This allows the secondary cluster to authenticate to the
      # primary storage account and read the global snapshot during DR recovery.
      name  = "AZURE_RECOVER_FROM_ACCOUNTKEY"
      value = local.primary_storage_account_key
    },
    {
      name  = "AZURE_RECOVER_FROM_ENDPOINT_BASE"
      value = local.primary_storage_acct_blob_endpoint
    },
    {
      # AZURE_RECOVER_FROM_OBJECT_KEY_PREFIX tells the secondary where to find
      # the global snapshots in the primary bucket (e.g., "z072ef-drpri" for
      # files stored under "z072ef-drpriglobalsnapshots/")
      name  = "AZURE_RECOVER_FROM_OBJECT_KEY_PREFIX"
      value = local.primary_storage_object_key_prefix
    },
    {
      # AZURE_RECOVER_FROM_ENCRYPTION_KEY must match the primary's AZURE_STORAGE_ENCRYPTION_KEY
      # This is required to decrypt the global snapshot data during DR recovery
      name  = "AZURE_RECOVER_FROM_ENCRYPTION_KEY"
      value = local.primary_encryption_key
    },
    {
      name  = "AZURE_RECOVER_FROM_REPLACE_REGION"
      value = var.azure_recover_from_replace_region != "" ? var.azure_recover_from_replace_region : "${local.primary_region}/${var.azure_resource_group_region}"
    },
    # NOTE: AZURE_RECOVER_FROM_REPLACE_BUCKET removed after testing.
    # This env var is NOT needed for DR recovery. The secondary cluster:
    # - Reads existing segments from primary bucket using AZURE_RECOVER_FROM_* credentials
    # - Writes new segments to its own bucket using AZURE_STORAGE_* credentials
    # The bucket entity from primary snapshot is marked readOnly=true, preventing uploads.
    # See BucketStorageUploadJob.scala:286-289 which refuses uploads to readOnly buckets.
    {
      name  = "ENABLE_ALERTS"
      value = "false"
    }
  ] : []

  # Active mode settings
  dr_active_envvars = var.dr == "active" ? [
    {
      name  = "ENABLE_ALERTS"
      value = "true"
    }
  ] : []

  # Common DR settings (applied to both active and standby)
  dr_common_envvars = var.dr != "" ? [
    {
      # Required for DR: allows LogScale to use endpoint config from bucket entities
      name  = "BUCKET_STORAGE_MULTIPLE_ENDPOINTS"
      value = "true"
    }
  ] : []

  # Combine all DR-related LogScale env vars
  logscale_dr_envvars = concat(local.dr_recovery_envvars, local.dr_active_envvars, local.dr_common_envvars)

  # =============================================================================
  # Reverse Recovery Environment Variables (for failback)
  # =============================================================================
  # These are NOT applied to the HumioCluster permanently. They are exported as
  # a Terraform output so the failback script can temporarily patch the primary's
  # HumioCluster with AZURE_RECOVER_FROM_* vars pointing to secondary storage.
  # This allows the primary to load the secondary's latest global snapshot during
  # failback, preserving any data ingested during the failover window.
  #
  # The REPLACE_REGION value is inverted: secondary_region/primary_region (the
  # snapshot was written by the secondary, so its region references need patching
  # to the primary's region).
  # =============================================================================

  reverse_recovery_envvars = var.dr == "active" && local.secondary_storage_acct_name != "" ? [
    {
      name  = "AZURE_RECOVER_FROM_BUCKET"
      value = local.secondary_storage_acct_container_name_from_remote
    },
    {
      name  = "AZURE_RECOVER_FROM_ACCOUNTNAME"
      value = local.secondary_storage_acct_name
    },
    {
      name  = "AZURE_RECOVER_FROM_ACCOUNTKEY"
      value = local.secondary_storage_account_key
    },
    {
      name  = "AZURE_RECOVER_FROM_ENDPOINT_BASE"
      value = local.secondary_storage_acct_blob_endpoint
    },
    {
      name  = "AZURE_RECOVER_FROM_OBJECT_KEY_PREFIX"
      value = local.secondary_storage_object_key_prefix
    },
    {
      name  = "AZURE_RECOVER_FROM_ENCRYPTION_KEY"
      value = local.secondary_encryption_key
    },
    {
      name  = "AZURE_RECOVER_FROM_REPLACE_REGION"
      value = "${local.secondary_region}/${var.azure_resource_group_region}"
    },
    # NOTE: BUCKET_STORAGE_MULTIPLE_ENDPOINTS is NOT included here because the
    # primary already has it via dr_common_envvars (dr="active"). Adding it in
    # the recovery patch would create a duplicate, which the operator rejects.
  ] : []

}
