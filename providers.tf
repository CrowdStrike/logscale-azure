
provider "azurerm" {
  subscription_id = var.azure_subscription_id
  environment     = var.azure_environment
  features {
    key_vault {
      purge_soft_delete_on_destroy    = true
      recover_soft_deleted_key_vaults = true
    }
  }
}

# Kubernetes provider - uses inline credentials from AKS module outputs
# No kubeconfig file is written to disk; credentials stay in Terraform memory only
provider "kubernetes" {
  host                   = module.azure-kubernetes.k8s_cluster_endpoint
  client_certificate     = base64decode(module.azure-kubernetes.client_certificate)
  client_key             = base64decode(module.azure-kubernetes.client_key)
  cluster_ca_certificate = base64decode(module.azure-kubernetes.cluster_ca_certificate)
}

# Helm provider - uses inline credentials from AKS module outputs
provider "helm" {
  kubernetes {
    host                   = module.azure-kubernetes.k8s_cluster_endpoint
    client_certificate     = base64decode(module.azure-kubernetes.client_certificate)
    client_key             = base64decode(module.azure-kubernetes.client_key)
    cluster_ca_certificate = base64decode(module.azure-kubernetes.cluster_ca_certificate)
  }
}
