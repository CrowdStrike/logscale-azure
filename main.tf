# Core networking: Resource Group, VNET, Subnets, Security Groups, NAT Gateways
module "azure-core" {
  source = "./modules/azure/core"

  subscription_id              = var.azure_subscription_id
  environment                  = var.azure_environment
  resource_group_region        = var.azure_resource_group_region
  vnet_address_space           = var.azure_vnet_address_space
  enable_azure_ddos_protection = var.enable_azure_ddos_protection

  network_subnet_aks_system_nodes          = var.network_subnet_aks_system_nodes
  network_subnet_kafka_nodes               = var.network_subnet_kafka_nodes
  network_subnet_aks_logscale_digest_nodes = var.network_subnet_aks_logscale_digest_nodes
  network_subnet_ingress_nodes             = var.network_subnet_aks_ingress_nodes
  network_subnet_ingest_nodes              = var.network_subnet_aks_ingest_nodes
  network_subnet_ui_nodes                  = var.network_subnet_aks_ui_nodes
  network_subnet_agc                       = [var.agc_subnet_address_prefix]

  provision_kafka_servers = var.provision_kafka_servers

  # DR function subnet for VNet-integrated failover function
  provision_dr_function_subnet = var.dr == "standby" && var.dr_failover_function_enabled

  logscale_lb_internal_only = var.logscale_lb_internal_only

  logscale_cluster_type = var.logscale_cluster_type

  tags = var.tags

  name_prefix = local.resource_name_prefix
}

# Key Vault for secrets
module "azure-keyvault" {
  source = "./modules/azure/keyvault"

  tags                        = var.tags
  purge_protection_enabled    = var.kv_purge_protection_enabled
  enabled_for_deployment      = var.kv_enabled_for_deployment
  enabled_for_disk_encryption = var.kv_enabled_for_disk_encryption
  soft_delete_retention_days  = var.kv_soft_delete_retention_days
  ip_ranges_allowed_kv_access = var.ip_ranges_allowed_kv_access

  enable_auditlogging_to_storage      = var.enable_auditlogging_to_storage
  enable_auditlogging_to_eventhub     = var.enable_auditlogging_to_eventhub
  enable_auditlogging_to_loganalytics = var.enable_auditlogging_to_loganalytics
  enable_kv_metrics_diag_logging      = var.enable_kv_metrics_diag_logging

  diag_logging_storage_account_id             = var.diag_logging_storage_account_id
  diag_logging_eventhub_name                  = var.diag_logging_eventhub_name
  diag_logging_eventhub_authorization_rule_id = var.diag_logging_eventhub_authorization_rule_id
  diag_logging_loganalytics_id                = var.diag_logging_loganalytics_id

  name_prefix = local.resource_name_prefix

  resource_group_name   = module.azure-core.resource_group_name
  resource_group_region = module.azure-core.resource_group_region
}

# AKS cluster
module "azure-kubernetes" {
  source                   = "./modules/azure/aks"
  subscription_id          = var.azure_subscription_id
  environment              = var.azure_environment
  admin_username           = var.admin_username
  admin_ssh_pubkey         = file(pathexpand(var.admin_ssh_pubkey))
  private_cluster_enabled  = var.kubernetes_private_cluster_enabled
  logscale_cluster_type    = var.logscale_cluster_type
  dr                       = var.dr
  tags                     = var.tags
  azure_policy_enabled     = var.aks_azure_policy_enabled
  cost_analysis_enabled    = var.aks_cost_analysis_enabled
  azure_availability_zones = var.azure_availability_zones

  kubernetes_version                  = var.aks_kubernetes_version
  k8s_automatic_upgrade_channel       = var.k8s_automatic_upgrade_channel
  k8s_node_os_upgrade_channel         = var.k8s_node_os_upgrade_channel
  k8s_maintenance_window_auto_upgrade = var.k8s_maintenance_window_auto_upgrade
  k8s_general_maintenance_windows     = var.k8s_general_maintenance_windows
  k8s_maintenance_window_node_os      = var.k8s_maintenance_window_node_os

  authorized_ip_ranges   = var.ip_ranges_allowed_to_kubeapi != null ? concat(var.ip_ranges_allowed_to_kubeapi, ["${module.azure-core.nat_gw_public_ip}/32"]) : null
  use_custom_certificate = var.use_own_certificate_for_ingress

  ip_ranges_allowed_https = var.ip_ranges_allowed_https

  enable_auditlogging_to_storage      = var.enable_auditlogging_to_storage
  enable_auditlogging_to_eventhub     = var.enable_auditlogging_to_eventhub
  enable_auditlogging_to_loganalytics = var.enable_auditlogging_to_loganalytics
  enable_kv_metrics_diag_logging      = var.enable_kv_metrics_diag_logging

  diag_logging_storage_account_id             = var.diag_logging_storage_account_id
  diag_logging_eventhub_name                  = var.diag_logging_eventhub_name
  diag_logging_eventhub_authorization_rule_id = var.diag_logging_eventhub_authorization_rule_id
  diag_logging_loganalytics_id                = var.diag_logging_loganalytics_id

  provision_kafka_servers = var.provision_kafka_servers

  name_prefix                           = local.resource_name_prefix
  azure_keyvault_secret_expiration_date = local.kv_item_expiration_date

  system_node_min_count       = local.node_group_definitions["system_node_min_node_count"]
  system_node_max_count       = local.node_group_definitions["system_node_max_node_count"]
  system_node_desired_count   = local.node_group_definitions["system_node_desired_node_count"]
  system_node_vmsize          = local.node_group_definitions["system_node_instance_type"]
  system_node_os_disk_size_gb = local.node_group_definitions["system_node_root_disk_size"]

  logscale_node_min_count       = local.node_group_definitions["logscale_digest_min_node_count"]
  logscale_node_max_count       = local.node_group_definitions["logscale_digest_max_node_count"]
  logscale_node_desired_count   = local.node_group_definitions["logscale_digest_desired_node_count"]
  logscale_node_vmsize          = local.node_group_definitions["logscale_digest_instance_type"]
  logscale_node_os_disk_size_gb = local.node_group_definitions["logscale_digest_root_disk_size"]

  logscale_ingress_node_min_count     = local.node_group_definitions["logscale_ingress_min_node_count"]
  logscale_ingress_node_max_count     = local.node_group_definitions["logscale_ingress_max_node_count"]
  logscale_ingress_node_desired_count = local.node_group_definitions["logscale_ingress_desired_node_count"]
  logscale_ingress_vmsize             = local.node_group_definitions["logscale_ingress_instance_type"]
  logscale_ingress_os_disk_size       = local.node_group_definitions["logscale_ingress_root_disk_size"]

  logscale_ingest_node_min_count     = local.node_group_definitions["logscale_ingest_min_node_count"]
  logscale_ingest_node_max_count     = local.node_group_definitions["logscale_ingest_max_node_count"]
  logscale_ingest_node_desired_count = local.node_group_definitions["logscale_ingest_desired_node_count"]
  logscale_ingest_vmsize             = local.node_group_definitions["logscale_ingest_instance_type"]
  logscale_ingest_os_disk_size       = local.node_group_definitions["logscale_ingest_root_disk_size"]

  logscale_ui_node_min_count     = local.node_group_definitions["logscale_ui_min_node_count"]
  logscale_ui_node_max_count     = local.node_group_definitions["logscale_ui_max_node_count"]
  logscale_ui_node_desired_count = local.node_group_definitions["logscale_ui_desired_node_count"]
  logscale_ui_vmsize             = local.node_group_definitions["logscale_ui_instance_type"]
  logscale_ui_os_disk_size       = local.node_group_definitions["logscale_ui_root_disk_size"]

  strimzi_node_instance_type   = local.node_group_definitions["strimzi_node_instance_type"]
  strimzi_node_min_count       = local.node_group_definitions["strimzi_node_min_node_count"]
  strimzi_node_max_count       = local.node_group_definitions["strimzi_node_max_node_count"]
  strimzi_node_desired_count   = local.node_group_definitions["strimzi_node_desired_node_count"]
  strimzi_node_os_disk_size_gb = local.node_group_definitions["strimzi_node_root_disk_size"]

  resource_group_name   = module.azure-core.resource_group_name
  resource_group_region = module.azure-core.resource_group_region
  resource_group_id     = module.azure-core.resource_group_id

  aks_system_nodes_subnet_id       = module.azure-core.system_nodes_subnet_id
  kafka_nodes_subnet_id            = module.azure-core.kafka_nodes_subnet_id
  logscale_digest_nodes_subnet_id  = module.azure-core.logscale_digest_nodes_subnet_id
  logscale_ingress_nodes_subnet_id = module.azure-core.logscale_ingress_nodes_subnet_id
  logscale_ingest_nodes_subnet_id  = module.azure-core.logscale_ingest_nodes_subnet_id
  logscale_ui_nodes_subnet_id      = module.azure-core.logscale_ui_nodes_subnet_id
  agc_subnet_id                    = module.azure-core.agc_subnet_id

  azure_keyvault_id = module.azure-keyvault.keyvault_id
}

# Storage account for LogScale object storage
module "logscale-storage-account" {
  source = "./modules/azure/storage"
  tags   = var.tags

  storage_account_replication = var.logscale_account_replication
  storage_account_kind        = var.logscale_account_kind
  storage_account_tier        = var.logscale_account_tier

  # DR active: merge secondary AKS outbound IPs so terraform apply doesn't remove them
  ip_ranges_allowed_storage_account_access = local.primary_merged_storage_ip_rules

  enable_auditlogging_to_storage      = var.enable_auditlogging_to_storage
  enable_auditlogging_to_eventhub     = var.enable_auditlogging_to_eventhub
  enable_auditlogging_to_loganalytics = var.enable_auditlogging_to_loganalytics

  diag_logging_storage_account_id             = var.diag_logging_storage_account_id
  diag_logging_eventhub_name                  = var.diag_logging_eventhub_name
  diag_logging_eventhub_authorization_rule_id = var.diag_logging_eventhub_authorization_rule_id
  diag_logging_loganalytics_id                = var.diag_logging_loganalytics_id

  create_container                      = true
  azure_keyvault_secret_expiration_date = local.kv_item_expiration_date

  name_prefix = "${local.resource_name_prefix}-logscale"

  azure_keyvault_id     = module.azure-keyvault.keyvault_id
  resource_group_region = module.azure-core.resource_group_region
  resource_group_name   = module.azure-core.resource_group_name

  # DR active: merge secondary subnets so terraform apply doesn't remove them
  vnet_subnets_allowed_storage_account_access = local.primary_merged_storage_vnet_rules

  # DR: Secondary cluster needs read access to primary storage
  # Only set on standby clusters - grants this cluster's identity read access to primary storage
  dr_primary_storage_account_id = var.dr == "standby" ? local.primary_storage_account_id : ""
  dr_local_principal_id         = var.dr == "standby" ? module.azure-kubernetes.k8s_cluster_principal_id : ""
}

# Pre-install: namespace, encryption key secret, and storage account key
module "pre-install" {
  source = "./modules/azure/pre-install"

  name_prefix        = local.resource_name_prefix
  logscale_namespace = var.logscale_cluster_k8s_namespace_name
  create_namespace   = !var.existing_logscale_namespace

  # DR: Pass primary encryption key for secondary cluster recovery
  # When dr="standby", use the primary encryption key from remote state (or fallback variable)
  # When dr="active" or "", generate a new key (empty string triggers random generation)
  dr_primary_encryption_key = var.dr == "standby" ? local.primary_encryption_key : ""

  # Storage account key (required because LogScale does not support Azure Workload Identity)
  storage_account_key = module.logscale-storage-account.storage_encryption_key

  depends_on = [
    module.azure-kubernetes
  ]
}

# LogScale Kubernetes deployment
module "logscale" {
  source = "git::https://github.com/CrowdStrike/logscale-kubernetes.git?ref=main"

  providers = {
    kubernetes = kubernetes
    helm       = helm
  }

  # Kubernetes cluster configuration
  k8s_cluster_name            = module.azure-kubernetes.k8s_cluster_name
  k8s_cluster_context         = module.azure-kubernetes.k8s_cluster_name
  kubeconfig_path             = module.azure-kubernetes.kubeconfig_path
  k8s_namespace_prefix        = var.logscale_cluster_k8s_namespace_name
  existing_logscale_namespace = true # Created by pre-install module

  # LogScale cluster configuration
  logscale_cluster_size = var.logscale_cluster_size
  logscale_cluster_type = var.logscale_cluster_type
  logscale_public_fqdn  = "${var.global_logscale_hostname}.trafficmanager.net"
  logscale_license      = var.logscale_license

  # Certificate configuration
  cert_issuer_email = var.cert_issuer_email

  # Node groups
  node_group_definitions = local.node_group_definitions

  # Gateway API (Azure Application Gateway for Containers)
  gateway_api_version     = var.gateway_api_version
  gateway_class_name      = var.gateway_class_name
  gateway_controller_name = "alb.networking.azure.io/alb-controller"
  gateway_parameters_ref = {
    kind      = "ApplicationLoadBalancer"
    name      = kubernetes_manifest.alb.manifest.metadata.name
    namespace = kubernetes_manifest.alb.manifest.metadata.namespace
    group     = "alb.networking.azure.io"
  }
  extra_gateway_annotations = merge(var.extra_gateway_annotations, {
    "alb.networking.azure.io/alb-namespace" = var.logscale_cluster_k8s_namespace_name
    "alb.networking.azure.io/alb-name"      = kubernetes_manifest.alb.manifest.metadata.name
  })
  deploy_gateway_api        = var.deploy_gateway_api
  resource_name_prefix      = local.resource_name_prefix

  # Azure storage env vars (static account key; Workload Identity not supported)
  user_logscale_envvars = concat([
    {
      name  = "AZURE_STORAGE_ACCOUNTNAME"
      value = module.logscale-storage-account.storage_acct_name
    },
    {
      name  = "AZURE_STORAGE_BUCKET"
      value = module.logscale-storage-account.storage_acct_container_name
    },
    {
      name  = "AZURE_STORAGE_ENDPOINT_BASE"
      value = module.logscale-storage-account.storage_acct_blob_endpoint
    },
    {
      name  = "AZURE_STORAGE_OBJECT_KEY_PREFIX"
      value = local.resource_name_prefix
    },
    {
      # From pre-install secret
      name = "AZURE_STORAGE_ACCOUNTKEY"
      valueFrom = {
        secretKeyRef = {
          name = module.pre-install.storage_encryption_key_secret_name
          key  = "azure-storage-account-key"
        }
      }
    },
    {
      # From pre-install secret
      name = "AZURE_STORAGE_ENCRYPTION_KEY"
      valueFrom = {
        secretKeyRef = {
          name = module.pre-install.storage_encryption_key_secret_name
          key  = "azure-storage-encryption-key"
        }
      }
    }
    ],
    local.logscale_dr_envvars,
  var.extra_user_logscale_envvars)

  # Kafka
  provision_kafka_servers = var.provision_kafka_servers

  # Component versions
  humio_operator_version           = var.humio_operator_version
  humio_operator_chart_version     = var.humio_operator_chart_version
  logscale_image_version           = var.logscale_image_version
  cm_version                       = var.cm_version
  topo_lvm_chart_version           = var.topo_lvm_chart_version
  strimzi_operator_version         = var.strimzi_operator_version
  strimzi_operator_chart_version   = var.strimzi_operator_chart_version
  humio_operator_extra_values      = var.humio_operator_extra_values

  # Tags
  tags = var.tags

  # DR: scales humio-operator to 0 replicas when "standby"
  dr = var.dr

  # DR: toggle pool-specific vs. catch-all service selectors
  dr_use_dedicated_routing = var.dr_use_dedicated_routing

  # DR: omit UI/ingest nodePools on standby to avoid operator reconciliation issues
  extra_humio_cluster_spec = var.dr == "standby" ? { nodePools = null } : {}

  # Certificate
  use_own_certificate_for_ingress = var.use_own_certificate_for_ingress

  # Per-cluster hostname: AGC FQDN (populated on re-apply after Gateway is Programmed)
  ingress_extra_hostnames = compact([local.agc_gateway_fqdn])

  # depends_on omitted: legacy module uses local providers; ordering via implicit refs
  ingress_depends_on_id = kubernetes_manifest.alb.manifest.metadata.name
}

# ALB controller federated identity credential and Helm release.
# Placed here (root module) so they can depend on module.logscale.module.crds,
# which installs the Gateway API CRDs required by the alb-controller Helm chart.
resource "azurerm_federated_identity_credential" "alb_controller" {
  name                = "aksfic"
  resource_group_name = module.azure-kubernetes.alb_controller_identity_rg
  parent_id           = module.azure-kubernetes.alb_controller_identity_id
  audience            = ["api://AzureADTokenExchange"]
  issuer              = module.azure-kubernetes.oidc_issuer_url
  subject             = "system:serviceaccount:kube-system:alb-controller-sa"
}

resource "helm_release" "alb_controller" {
  name       = "alb-controller"
  repository = "oci://mcr.microsoft.com/application-lb/charts"
  chart      = "alb-controller"
  version    = var.alb_controller_version
  namespace  = "kube-system"

  set {
    name  = "albController.namespace"
    value = "kube-system"
  }

  set {
    name  = "albController.podIdentity.clientID"
    value = module.azure-kubernetes.alb_controller_client_id
  }

  depends_on = [
    module.azure-kubernetes,
    azurerm_federated_identity_credential.alb_controller,
    module.pre-install,
  ]
}

# Traffic Manager for DR failover routing (primary cluster only)
module "traffic-manager" {
  count  = var.manage_traffic_manager && var.dr == "active" ? 1 : 0
  source = "./modules/azure/traffic-manager"

  name_prefix             = local.resource_name_prefix
  resource_group_name     = module.azure-core.resource_group_name
  location                = module.azure-core.resource_group_region
  dns_zone_name           = var.traffic_manager_dns_zone_name
  dns_zone_resource_group = var.traffic_manager_dns_zone_resource_group
  global_hostname         = var.global_logscale_hostname

  # Skip Azure DNS CNAME creation when DNS is managed externally (e.g., AWS Route 53)
  create_azure_dns_record = var.traffic_manager_create_dns_record

  # Primary endpoint targets the AGC Gateway FQDN
  primary_endpoint_target = local.agc_gateway_fqdn

  # Secondary endpoint is added by the standby cluster using azapi_resource
  # Secondary endpoint is added by the standby cluster's DR failover function
  secondary_endpoint_target = ""

  # Traffic Manager health check settings (configurable for faster testing)
  health_check_interval_seconds   = var.traffic_manager_health_check_interval
  health_check_timeout_seconds    = var.traffic_manager_health_check_timeout
  health_check_tolerated_failures = var.traffic_manager_tolerated_failures

  tags = var.tags

  depends_on = [module.logscale]
}

# DR Failover Function (standby cluster only)
module "dr-failover-function" {
  count  = var.dr == "standby" && var.dr_failover_function_enabled ? 1 : 0
  source = "./modules/azure/dr-failover-function"

  name_prefix           = local.resource_name_prefix
  resource_group_name   = module.azure-core.resource_group_name
  location              = module.azure-core.resource_group_region
  function_app_location = var.dr_failover_function_location
  function_app_sku      = var.dr_failover_function_sku

  # AKS cluster configuration
  aks_cluster_name   = module.azure-kubernetes.k8s_cluster_name
  aks_resource_group = module.azure-core.resource_group_name
  operator_namespace = var.logscale_cluster_k8s_namespace_name

  # Failover configuration
  pre_failover_failure_seconds = var.dr_failover_function_pre_failover_failure_seconds
  cooldown_seconds             = var.dr_failover_function_cooldown_seconds
  max_retries                  = var.dr_failover_function_max_retries

  # Traffic Manager endpoint to monitor (from primary cluster via remote state)
  primary_traffic_manager_endpoint_id = local.primary_traffic_manager_endpoint_id

  # Secondary endpoint target (AGC Gateway FQDN) for Traffic Manager registration
  secondary_endpoint_target = local.agc_gateway_fqdn

  # SCM deployment access - allow deployer IPs to publish function code via zip_deploy_file
  # Uses the same IP ranges allowed to access the Kubernetes API
  scm_allowed_ip_ranges = var.ip_ranges_allowed_to_kubeapi

  # VNet integration: route function outbound traffic through dedicated subnet → NAT gateway
  virtual_network_subnet_id = module.azure-core.dr_function_subnet_id

  tags = var.tags

  depends_on = [module.logscale]
}
