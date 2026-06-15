
# Kubernetes information
output "k8s_cluster_principal_id" {
  value = azurerm_kubernetes_cluster.k8s.identity[0].principal_id
}

output "k8s_cluster_name" {
  value = azurerm_kubernetes_cluster.k8s.name
}

output "k8s_cluster_endpoint" {
  value = azurerm_kubernetes_cluster.k8s.kube_config.0.host
}

output "k8s_cluster_id" {
  value = azurerm_kubernetes_cluster.k8s.id
}

output "kube_config" {
  description = "Raw kubeconfig for the AKS cluster."
  value       = azurerm_kubernetes_cluster.k8s.kube_config_raw
  sensitive   = true
}

output "client_certificate" {
  description = "Base64-encoded client certificate for the AKS cluster."
  value       = azurerm_kubernetes_cluster.k8s.kube_config.0.client_certificate
  sensitive   = true
}

output "client_key" {
  description = "Base64-encoded client key for the AKS cluster."
  value       = azurerm_kubernetes_cluster.k8s.kube_config.0.client_key
  sensitive   = true
}

output "cluster_ca_certificate" {
  description = "Base64-encoded cluster CA certificate for the AKS cluster."
  value       = azurerm_kubernetes_cluster.k8s.kube_config.0.cluster_ca_certificate
  sensitive   = true
}

# Key Vault secret names for AKS credentials
output "k8s_kube_config_kv_name" {
  value = azurerm_key_vault_secret.kube-config.name
}
output "k8s_client_certificate_kv_name" {
  value = azurerm_key_vault_secret.client-cert.name
}
output "k8s_client_key_kv_name" {
  value = azurerm_key_vault_secret.client-key.name
}
output "k8s_cluster_ca_certificate_kv_name" {
  value = azurerm_key_vault_secret.cluster-ca-cert.name
}

output "kubeconfig_path" {
  description = "Absolute path to the cluster-specific kubeconfig file written to the root module directory."
  value       = local_sensitive_file.kubeconfig.filename
}

output "effective_outbound_ips" {
  description = "AKS cluster effective outbound public IP resource IDs (used by pods for egress). Resolve to IP addresses via azapi or azurerm_public_ip data source after the cluster exists."
  value       = tolist(azurerm_kubernetes_cluster.k8s.network_profile[0].load_balancer_profile[0].effective_outbound_ips)
}

output "alb_controller_client_id" {
  description = "Client ID of the ALB controller managed identity. Used by the root module to configure the Helm release."
  value       = azurerm_user_assigned_identity.alb_controller.client_id
}

output "alb_controller_identity_id" {
  description = "Resource ID of the ALB controller managed identity. Used by the root module for the federated credential."
  value       = azurerm_user_assigned_identity.alb_controller.id
}

output "alb_controller_identity_rg" {
  description = "Resource group of the ALB controller managed identity (the AKS node resource group)."
  value       = azurerm_kubernetes_cluster.k8s.node_resource_group
}

output "oidc_issuer_url" {
  description = "OIDC issuer URL for the AKS cluster. Used by the root module for the ALB controller federated identity credential."
  value       = azurerm_kubernetes_cluster.k8s.oidc_issuer_url
}