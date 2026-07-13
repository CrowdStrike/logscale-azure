[![CrowdStrike Falcon](https://raw.githubusercontent.com/CrowdStrike/falconpy/main/docs/asset/cs-logo.png)]((https://www.crowdstrike.com/)) [![Twitter URL](https://img.shields.io/twitter/url?label=Follow%20%40CrowdStrike&style=social&url=https%3A%2F%2Ftwitter.com%2FCrowdStrike)](https://twitter.com/CrowdStrike)<br/>

# LogScale Reference Automations for Azure v2

This repository contains Terraform configurations to deploy an Azure-based architecture suitable for a kubernetes-based Logscale deployment. It leverages multiple Azure services including Azure Key Vault, Azure Kubernetes Service, and Azure Storage.

**🚀 Targeted Deployment** - This module integrates directly with logscale-kubernetes and requires careful dependency management for reliable deployment.

## Prerequisites

### Repository Structure
**IMPORTANT**: The `logscale-kubernetes` repository must be present as a sibling directory:
```
reference_architecture/
├── azure/
│   └── logscale-azure-v2/     # This repository
└── logscale-kubernetes/        # Required sibling directory
```

### Required Tools
- **Terraform 1.0+**, **kubectl 1.28+**, **Azure CLI 2.68.0+**, **git 2.0+**

### Azure Requirements
- Active Azure subscription with **Owner role**
- Sufficient quota for AKS clusters, storage accounts, and networking resources
- **LogScale license** (required for kubernetes deployment phase)

## Deployment Steps

### Quick Start

#### 1. Clone Repositories
Ensure both repositories are in sibling directories:
```bash
git clone <logscale-azure-v2-repo>
git clone <logscale-kubernetes-repo>
```

#### 2. Configure Deployment
```bash
cd logscale-azure-v2
cp example.tfvars terraform.tfvars
# Edit terraform.tfvars with your settings (subscription ID, SSH key, LogScale license, etc.)
```

#### 3. Configure Remote State

This repository includes a `backend.tf` that uses Azure Blob Storage for Terraform state. You must configure the backend before running `terraform init`. See [Remote State Configuration](#remote-state-configuration-recommended) for creating the storage account, then create a backend config file:

```bash
cp backend-configs/example-primary.hcl backend-configs/my-backend.hcl
# Edit my-backend.hcl: set resource_group_name, storage_account_name, container_name, and key
```

#### 4. Targeted Deployment

The deployment uses targeted applies to manage dependencies. Steps must run in order:

```bash
az login
terraform init -backend-config=backend-configs/my-backend.hcl

# 1. Infrastructure: networking, Key Vault, AKS cluster, storage account
terraform apply \
  -target="module.azure-core" \
  -target="module.azure-keyvault" \
  -target="module.azure-kubernetes" \
  -target="module.logscale-storage-account"

# 2. Configure kubectl
export KUBECONFIG=$(terraform output -raw kubeconfig_path)
kubectl get nodes

# 3. Pre-install (namespace, secrets) and CRDs (cert-manager, strimzi, humio-operator)
terraform apply \
  -target="module.pre-install" \
  -target="module.logscale.module.crds"

# 4. ALB controller (installs alb.networking.azure.io CRDs)
terraform apply \
  -target="helm_release.alb_controller"

# 5. AGC provisioning and LogScale application stack
#    (separate apply so the Kubernetes provider re-initializes and sees the new CRDs)
terraform apply \
  -target="kubernetes_manifest.alb" \
  -target="module.logscale"

# 6. Wait for AGC gateway to receive its FQDN (required before full apply reads it)
kubectl wait --for=jsonpath='{.status.addresses[0].type}'=Hostname \
  gateway/$(terraform output -raw k8s_cluster_name)-gateway \
  -n <logscale_cluster_k8s_namespace_name> \
  --timeout=10m

# 7. Complete deployment (remaining resources)
terraform apply
```

## Remote State Configuration (Recommended)

For team collaboration and production deployments, use Azure Storage as the Terraform backend:

### 1. Create Storage Account for State
```bash
# Set variables
RESOURCE_GROUP_NAME="terraform-state-rg"
STORAGE_ACCOUNT_NAME="terraformstate$(date +%s)"  # Must be globally unique
CONTAINER_NAME="tfstate"
LOCATION="eastus"  # Choose your preferred region

# Create resources
az group create --name $RESOURCE_GROUP_NAME --location $LOCATION
az storage account create --resource-group $RESOURCE_GROUP_NAME --name $STORAGE_ACCOUNT_NAME --sku Standard_LRS --encryption-services blob
az storage container create --name $CONTAINER_NAME --account-name $STORAGE_ACCOUNT_NAME
```

### 2. Configure Backend
The repository includes a `backend.tf` with partial backend configuration. Provide your backend values at init time using a config file:
```bash
# For non-DR deployments, create a single backend config file:
cp backend-configs/example-primary.hcl backend-configs/my-backend.hcl
# Edit my-backend.hcl: uncomment and update resource_group_name, storage_account_name,
# container_name, and key with your actual values

# Initialize with your backend config
terraform init -backend-config=backend-configs/my-backend.hcl
```

## Architecture

### Infrastructure Components
- **Azure Kubernetes Service (AKS)** with 5 specialized node pools
- **Azure Key Vault** for encryption keys and secrets
- **Azure Storage Account** for LogScale data persistence
- **Virtual Network** with 6 dedicated subnets
- **Public/Private Load Balancer** options for ingress

### Cluster Types
- **basic**: System + LogScale digest nodes
- **ingress**: Adds dedicated ingress nodes
- **dedicated-ui**: Adds dedicated UI nodes
- **advanced**: Full deployment with separate ingest nodes

### Cluster Sizes
Pre-configured sizing from **xsmall** (development) to **xlarge** (enterprise production)

## Network Options

### Public Access (Default)
- External load balancer for LogScale access
- Suitable for development and testing

### Private/Internal (Enterprise)
Set these in `terraform.tfvars`:
```hcl
kubernetes_private_cluster_enabled = true
logscale_lb_internal_only          = true
```
- Private AKS cluster and internal load balancer
- Requires VPN/ExpressRoute for access
- Recommended for production environments

## Disaster Recovery (DR)

This repository supports active-standby DR across Azure regions with automated failover.

> **Important:** Primary and secondary clusters must be deployed in [Azure paired regions](https://learn.microsoft.com/en-us/azure/reliability/cross-region-replication-azure#azure-cross-region-replication-pairings-for-all-geographies) (e.g., `eastus2`/`centralus`). Storage VNet service endpoint ACLs require paired regions for cross-region access.

### DR Architecture

| Component | Primary | Secondary |
|-----------|---------|-----------|
| **Mode** | `dr = "active"` | `dr = "standby"` |
| **LogScale** | Running, serving traffic | Operator scaled to 0 |
| **Traffic Manager** | Priority 1 (Online) | Priority 2 (Degraded) |
| **Storage** | Read/write | Read-only access to primary |

### DR Remote State Configuration

DR deployments use **partial backend configuration** with **Terraform workspaces** to manage primary and secondary clusters from the same codebase. Backend values are provided at init time using files in `backend-configs/`.

| Cluster | Backend Config | Workspace | State File |
|---------|---------------|-----------|------------|
| Primary | `backend-configs/production-primary.hcl` | `primary` | `logscale-azure-primary.tfstate` |
| Secondary | `backend-configs/production-secondary.hcl` | `secondary` | `logscale-azure-secondary.tfstate` |

Templates (if you need to create your own backend config files):
- `backend-configs/example-primary.hcl`
- `backend-configs/example-secondary.hcl`

Example `backend-configs/production-primary.hcl`:
```hcl
resource_group_name  = "terraform-state-rg"
storage_account_name = "tfstatelogscaleazure"
container_name       = "tfstate"
key                  = "logscale-azure-primary.tfstate"
```

The secondary cluster reads the primary's state via `terraform_remote_state` data source (configured in `primary_remote_state_config` variable with the primary's backend key).

### DR Setup

#### 1. Configure Backend for DR State

DR deployments require a backend storage account for Terraform state. Create one if you don't already have one (see [Remote State Configuration](#remote-state-configuration-recommended) above), then create backend config files:

```bash
cp backend-configs/example-primary.hcl backend-configs/production-primary.hcl
cp backend-configs/example-secondary.hcl backend-configs/production-secondary.hcl
# Edit both files: uncomment and update resource_group_name, storage_account_name,
# container_name, and key with your actual values
```

#### 2. Configure Primary and Secondary tfvars

Create tfvars files for each cluster. See the [DR Operation Guide](https://library.humio.com/deployment/dr-azure-operations.html) Section 4.10 for minimal DR-relevant variable examples.

**Primary tfvars** (`primary-<region>.tfvars`):
```hcl
dr                         = "active"
azure_resource_group_region = "<primary-region>"   # Must be paired with secondary region
manage_traffic_manager         = true
global_logscale_hostname   = "logscale-dr"
traffic_manager_dns_zone_name  = "example.com"
# Add after secondary is deployed (enables storage firewall merging and reverse recovery)
# secondary_remote_state_config = {
#   backend   = "azurerm"
#   workspace = "secondary"
#   config = {
#     resource_group_name  = "terraform-state-rg"
#     storage_account_name = "<your_storage_account_name>"
#     container_name       = "tfstate"
#     key                  = "logscale-azure-secondary.tfstate"
#   }
# }
# ... other variables (subscription ID, SSH key, LogScale license, etc.)
```

**Secondary tfvars** (`secondary-<region>.tfvars`):
```hcl
dr                         = "standby"
azure_resource_group_region = "<secondary-region>"  # Must be paired with primary region
dr_use_dedicated_routing       = false
traffic_manager_dns_zone_name  = "example.com"
global_logscale_hostname   = "logscale-dr"          # Must match primary
primary_remote_state_config = {
  backend   = "azurerm"
  workspace = "primary"
  config = {
    resource_group_name  = "terraform-state-rg"
    storage_account_name = "<your_storage_account_name>"
    container_name       = "tfstate"
    key                  = "logscale-azure-primary.tfstate"
  }
}
# ... other variables (subscription ID, SSH key, LogScale license, etc.)
```

#### 3. Initialize Workspaces (First Time Only)

> **Note:** Primary and secondary use separate backend state files (different `key` values). Switching between them requires `terraform init -backend-config=... -reconfigure` — a simple `terraform workspace select` is not sufficient.

```bash
# Initialize with primary backend config and create workspace
terraform init -backend-config=backend-configs/production-primary.hcl
terraform workspace new primary

# Reinitialize with secondary backend config and create workspace
terraform init -backend-config=backend-configs/production-secondary.hcl -reconfigure
terraform workspace new secondary
```

#### 4. Deploy Primary Cluster

```bash
# Switch to primary backend and workspace
terraform workspace select default
terraform init -backend-config=backend-configs/production-primary.hcl -reconfigure
terraform workspace select primary

# 1. Infrastructure: networking, Key Vault, AKS cluster, storage account
terraform apply -var-file=primary-<region>.tfvars \
  -target="module.azure-core" \
  -target="module.azure-keyvault" \
  -target="module.azure-kubernetes" \
  -target="module.logscale-storage-account"

# 2. Configure kubectl
export KUBECONFIG=$(terraform output -raw kubeconfig_path)
kubectl get nodes

# 3. Pre-install (namespace, secrets) and CRDs
terraform apply -var-file=primary-<region>.tfvars \
  -target="module.pre-install" \
  -target="module.logscale.module.crds"

# 4. ALB controller (installs alb.networking.azure.io CRDs)
terraform apply -var-file=primary-<region>.tfvars \
  -target="helm_release.alb_controller"

# 5. AGC provisioning and LogScale application stack
#    (separate apply so the Kubernetes provider re-initializes and sees the new CRDs)
terraform apply -var-file=primary-<region>.tfvars \
  -target="kubernetes_manifest.alb" \
  -target="module.logscale"

# 6. Wait for AGC gateway to receive its FQDN (required before full apply reads it)
kubectl wait --for=jsonpath='{.status.addresses[0].type}'=Hostname \
  gateway/$(terraform output -raw k8s_cluster_name)-gateway \
  -n <logscale_cluster_k8s_namespace_name> \
  --timeout=10m

# 7. Full apply (Traffic Manager + remaining resources)
terraform apply -var-file=primary-<region>.tfvars
```

#### 5. Deploy Secondary Cluster

```bash
# Switch to secondary backend and workspace
terraform workspace select default
terraform init -backend-config=backend-configs/production-secondary.hcl -reconfigure
terraform workspace select secondary

# 1. Infrastructure: networking, Key Vault, AKS cluster
#    Note: storage account must be applied separately because the cross-region
#    role assignment depends on the AKS principal ID (not known until after AKS is created)
terraform apply -var-file=secondary-<region>.tfvars \
  -target="module.azure-core" \
  -target="module.azure-keyvault" \
  -target="module.azure-kubernetes"

# 2. Infrastructure: storage account (requires AKS principal from step 1)
terraform apply -var-file=secondary-<region>.tfvars \
  -target="module.azure-core" \
  -target="module.azure-keyvault" \
  -target="module.azure-kubernetes" \
  -target="module.logscale-storage-account"

# 3. Configure kubectl
export KUBECONFIG=$(terraform output -raw kubeconfig_path)
kubectl get nodes

# 4. Pre-install (namespace, secrets) and CRDs
terraform apply -var-file=secondary-<region>.tfvars \
  -target="module.pre-install" \
  -target="module.logscale.module.crds"

# 5. ALB controller (installs alb.networking.azure.io CRDs)
terraform apply -var-file=secondary-<region>.tfvars \
  -target="helm_release.alb_controller"

# 6. AGC provisioning and LogScale application stack
#    (separate apply so the Kubernetes provider re-initializes and sees the new CRDs)
terraform apply -var-file=secondary-<region>.tfvars \
  -target="kubernetes_manifest.alb" \
  -target="module.logscale"

# 7. Wait for AGC gateway to receive its FQDN (required before full apply reads it)
kubectl wait --for=jsonpath='{.status.addresses[0].type}'=Hostname \
  gateway/$(terraform output -raw k8s_cluster_name)-gateway \
  -n <logscale_cluster_k8s_namespace_name> \
  --timeout=10m

# 8. Full apply (DR failover function + remaining resources)
terraform apply -var-file=secondary-<region>.tfvars
```

#### 6. Re-apply Primary (Storage Firewall Merging)

After the secondary is deployed, re-apply the primary to merge the secondary's subnet IDs into the primary's storage firewall rules (via `secondary_remote_state_config`). This enables the secondary cluster to read from the primary's storage during failover.

```bash
# Switch to primary backend and workspace
terraform workspace select default
terraform init -backend-config=backend-configs/production-primary.hcl -reconfigure
terraform workspace select primary

# Re-apply to merge secondary subnet into primary storage firewall
terraform apply -var-file=primary-<region>.tfvars
```

**For the complete deployment guide with verification steps, see the [DR Operation Guide](https://library.humio.com/deployment/dr-azure-operations.html) Section 4.10.**

### DR Failover (Automatic)

When primary fails:
1. Traffic Manager detects unhealthy endpoint (~90s)
2. Azure Monitor alert fires
3. Azure Function scales secondary `humio-operator` 0→1
4. Primary Traffic Manager endpoint is automatically disabled to prevent uncontrolled failback
5. Secondary loads snapshot from primary storage
6. Traffic routes to secondary (~2-3 min total)

### DR Failback (Manual)

> **Warning:** The steps below perform a simplified failback that **does not recover data ingested by the secondary during the failover window**. For a data-preserving failback (reverse recovery), follow Phase 3 in the [DR Operation Guide](https://library.humio.com/deployment/dr-azure-operations.html). That procedure cold-starts the primary with `AZURE_RECOVER_FROM_*` env vars pointing at the secondary's storage bucket.

```bash
# 1. Restore primary cluster
terraform workspace select default
terraform init -backend-config=backend-configs/production-primary.hcl -reconfigure
terraform workspace select primary
terraform apply -var-file=primary-<region>.tfvars

# 2. Re-enable primary Traffic Manager endpoint
az network traffic-manager endpoint update \
  --resource-group <resource-group> \
  --profile-name <tm-profile-name> \
  --name <primary-endpoint-name> \
  --type externalEndpoints \
  --endpoint-status Enabled

# 3. Reset secondary to standby
terraform workspace select default
terraform init -backend-config=backend-configs/production-secondary.hcl -reconfigure
terraform workspace select secondary
terraform apply -var-file=secondary-<region>.tfvars
```

### Key DR Variables

| Variable | Primary | Secondary |
|----------|---------|-----------|
| `dr` | `"active"` | `"standby"` |
| `primary_remote_state_config` | Not set | Points to primary workspace |
| `secondary_remote_state_config` | Points to secondary workspace | Not set |
| `manage_traffic_manager` | `true` | Not set (defaults to `false`) |
| `dr_use_dedicated_routing` | Not set (defaults to `true`) | `false` for Phase 1 failover |
| `global_logscale_hostname` | Set (e.g., `"logscale-dr"`) | Must match primary |

### Key DR Terraform Outputs

| Output | Description |
|--------|-------------|
| `reverse_recovery_envvars` | `AZURE_RECOVER_FROM_*` env vars for failback (primary only) |
| `AZURE_STORAGE_OBJECT_KEY_PREFIX` | Blob name prefix for global snapshots and data segments |
| `dr_storage_access_subnet_ids` | Subnet IDs for cross-region storage firewall rules |
| `aks_effective_outbound_ips` | AKS outbound IPs for cross-region storage firewall rules |

### DR Documentation

- **[DR Operation Guide](https://library.humio.com/deployment/dr-azure-operations.html)** — Step-by-step runbook for deployment, failover, failback, and reverse recovery
- **[Azure DR Technical Reference](https://library.humio.com/deployment/dr-azure-technical.html)** — Architecture deep-dive on networking, storage, DR env vars

## Troubleshooting

### Common Issues

**kubectl Configuration Issues**: Configure kubectl using the Terraform output:
```bash
export KUBECONFIG=$(terraform output -raw kubeconfig_path)
kubectl get nodes
```

### DR-Specific Issues

**Key Vault Firewall Blocking Access** (`ForbiddenByFirewall`):
When deploying `module.azure-kubernetes`, the AKS module needs to create a disk encryption key in Key Vault. If your current public IP is not in `ip_ranges_allowed_kv_access`, you'll see:
```
Error: checking for presence of existing Key "diskkey-...": StatusCode=403 -- "Client address is not authorized"
```
**Fix**: Add your current IP to `ip_ranges_allowed_kv_access` in your tfvars, re-apply `module.azure-keyvault`, then retry the AKS deployment. Find your IP with `curl -s ifconfig.me`.

**Availability Zone Not Supported** (`AvailabilityZoneNotSupported`):
Not all VM sizes are available in all zones for every region. You may see:
```
Error: The zone(s) '2' for resource 'lssysnode' is not supported. The supported zones for location 'eastus2' are '3,1'
```
**Fix**: Update `azure_availability_zones` in your tfvars to only include supported zones for your region and VM size. Check available zones with:
```bash
az vm list-skus --location <region> --size <vm-size> --query "[].locationInfo[].zones" -o table
```

**Zone Allocation Failure** (`OverconstrainedZonalAllocationRequest`):
Even when zones are "supported", capacity constraints can prevent allocation:
```
Error: Allocation failed. VM(s) with the following constraints cannot be allocated
```
**Fix**: Reduce the number of availability zones (e.g., from `[1, 2, 3]` to `[1, 3]`) or try a different VM size. If the failed apply created orphaned node pools in Azure, you'll need to import them before retrying:
```bash
terraform import -var-file=<your>.tfvars \
  'module.azure-kubernetes.azurerm_kubernetes_cluster_node_pool.logscale-nodes' \
  '/subscriptions/<sub-id>/resourceGroups/<rg>/providers/Microsoft.ContainerService/managedClusters/<cluster>/agentPools/lsdigestnode'
```

**Traffic Manager DNS Name Conflict** (`409 Conflict`):
Traffic Manager DNS names (from `global_logscale_hostname`) must be globally unique across all Azure subscriptions:
```
Error: Domain name logscale-dr.trafficmanager.net is not available
```
**Fix**: Choose a unique `global_logscale_hostname` in both primary and secondary tfvars.

**Switching Between Primary and Secondary Workspaces**:
Since DR uses separate backend state files, `terraform workspace select` alone won't work. You must re-initialize the backend first. Additionally, you must select the `default` workspace before reinitializing, otherwise terraform will fail with `Error: Failed to select workspace: EOF` if the current workspace name doesn't exist in the target backend:
```bash
# To switch to primary:
terraform workspace select default
terraform init -backend-config=backend-configs/production-primary.hcl -reconfigure
terraform workspace select primary

# To switch to secondary:
terraform workspace select default
terraform init -backend-config=backend-configs/production-secondary.hcl -reconfigure
terraform workspace select secondary
```

**State Key Version Mismatch**:
Ensure the `key` in `primary_remote_state_config` (in the secondary tfvars) exactly matches the `key` in `backend-configs/production-primary.hcl`. A mismatch (e.g., `v2` vs `v3`) will prevent the secondary from reading the primary's state outputs.

## Documentation

- **[DR Operation Guide](https://library.humio.com/deployment/dr-azure-operations.html)**: Deployment, failover, failback, and reverse recovery runbook
- **[Azure DR Technical Reference](https://library.humio.com/deployment/dr-azure-technical.html)**: DR architecture and operations
- **[Azure LogScale Reference Architecture](https://library.humio.com/deployment/installation-k8s-ref-arch.html)**: Official LogScale Kubernetes documentation
- **[Terraform Azure Provider](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs)**: Azure resource documentation

## Key Features

### Secure Azure Integration
- **Azure Key Vault** integration for secrets and encryption keys
- **Azure Storage** with secure access key management via Key Vault
- **Lifecycle management** to prevent unnecessary secret recreation

### Kubernetes-Native Deployment
- **Helm-based** LogScale deployment using official charts
- **CRD-based** configuration following Kubernetes best practices
- **Strimzi Kafka** operator for robust message streaming

### Production-Ready Architecture
- **Multi-node pool** design for workload isolation
- **Availability zone** distribution for high availability
- **Network security groups** with least-privilege access
- **Encrypted storage** for data at rest

## Support

LogScale Reference Automations for Azure v2 (logscale-azure-v2) is an open source project, not a CrowdStrike product. As such, it carries no formal support, expressed or implied.
