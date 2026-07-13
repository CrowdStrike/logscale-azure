/**
 * ## Module: azure/pre-install
 * This module handles pre-installation tasks for LogScale on Azure, including:
 * - Creating the LogScale namespace
 * - Generating or accepting a storage encryption key
 * - Creating a Kubernetes secret for the encryption key and storage account key
 *
 * This aligns with the AWS, GCP, and OCI implementations where encryption keys
 * are managed in a pre-install phase.
 */

# Namespace creation
resource "kubernetes_namespace_v1" "logscale" {
  count = var.create_namespace ? 1 : 0

  metadata {
    name = var.logscale_namespace
  }
}

# Generate encryption key if not provided (primary cluster)
resource "random_password" "storage_encryption_key" {
  count = var.dr_primary_encryption_key == "" ? 1 : 0

  length  = 32
  special = false
}

# Kubernetes secret for encryption key and storage account key
resource "kubernetes_secret_v1" "logscale_storage_encryption_key" {
  metadata {
    name      = var.encryption_key_secret_name
    namespace = var.logscale_namespace
  }

  data = {
    "azure-storage-encryption-key" = var.dr_primary_encryption_key != "" ? var.dr_primary_encryption_key : random_password.storage_encryption_key[0].result
    "azure-storage-account-key"    = var.storage_account_key
  }

  type = "Opaque"

  depends_on = [kubernetes_namespace_v1.logscale]
}
