# Backend Configuration: Example - Primary Workspace
#
# Copy this file and update values:
#   cp backend-configs/example-primary.hcl backend-configs/production-primary.hcl
#
# Usage:
#   terraform init -backend-config=backend-configs/production-primary.hcl
#   terraform workspace select primary

# resource_group_name  = "terraform-state-rg"
# storage_account_name = "<your_storage_account_name>"
# container_name       = "tfstate"
# key                  = "logscale-azure-primary.tfstate"
# encrypt              = true
