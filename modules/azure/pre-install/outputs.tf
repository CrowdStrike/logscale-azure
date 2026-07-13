/**
 * ## Module: azure/pre-install
 * Outputs for the pre-install module.
 */

output "storage_encryption_key_value" {
  description = "The storage encryption key value. Export this from primary cluster for DR secondary deployment."
  value       = var.dr_primary_encryption_key != "" ? var.dr_primary_encryption_key : random_password.storage_encryption_key[0].result
  sensitive   = true
}

output "storage_encryption_key_secret_name" {
  description = "Name of the Kubernetes secret containing the storage encryption key."
  value       = kubernetes_secret_v1.logscale_storage_encryption_key.metadata[0].name
}
