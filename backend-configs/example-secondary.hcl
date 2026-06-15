# Backend Configuration: Example - Secondary Workspace
#
# Copy this file and update values:
#   cp backend-configs/example-secondary.hcl backend-configs/production-secondary.hcl
#
# Usage:
#   terraform init -backend-config=backend-configs/production-secondary.hcl
#   terraform workspace select secondary

# resource_group_name  = "terraform-state-rg"
# storage_account_name = "<your_storage_account_name>"
# container_name       = "tfstate"
# key                  = "logscale-azure-secondary.tfstate"
# encrypt              = true
