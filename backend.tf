# Terraform Backend Configuration for Azure
# This configuration uses Azure Blob Storage to store Terraform state
# and provides state locking functionality via blob leases.
#
# IMPORTANT: This file uses partial backend configuration. Provide backend
# values during terraform init using -backend-config flags or files in
# backend-configs/.
#
# Example:
#   terraform init -backend-config=backend-configs/production-primary.hcl

terraform {
  backend "azurerm" {
    # resource_group_name, storage_account_name, container_name, and key
    # are provided via -backend-config flags
  }
}
