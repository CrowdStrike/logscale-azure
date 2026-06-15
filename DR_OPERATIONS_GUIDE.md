# Logscale on Azure Disaster Recovery (DR) Operation Guide

This guide explains how to set up Disaster Recovery (DR) for LogScale with Terraform across two Azure regions and how to promote the secondary cluster to active. It keeps only the necessary steps and explanations, aligned with the included diagrams.

See also: [Azure DR Technical Reference](https://wiki.cs.sys/spaces/RAH/pages/824858338/Azure+DR+Technical+Reference) (networking/security deep dive).

If you are actively responding to an incident, start with [Section 5.2. Stage 2 Failover](#52-stage-2-failover---scale-up-humio-and-read-global-snapshot).

## Table of Contents

<table>
<tr><th>Contents</th></tr>
<tr><td>1.&nbsp;&nbsp;<a href="#1-proposal">Proposal</a></td></tr>
<tr><td>2.&nbsp;&nbsp;<a href="#2-executive-summary">Executive Summary</a></td></tr>
<tr><td>&emsp;2.1&nbsp;&nbsp;<a href="#21-key-capabilities">Key Capabilities</a></td></tr>
<tr><td>3.&nbsp;&nbsp;<a href="#3-prerequisites">Prerequisites</a></td></tr>
<tr><td>&emsp;3.1&nbsp;&nbsp;<a href="#31-software-requirements">Software Requirements</a></td></tr>
<tr><td>&emsp;3.2&nbsp;&nbsp;<a href="#32-azure-account-requirements">Azure Account Requirements</a></td></tr>
<tr><td>&emsp;3.3&nbsp;&nbsp;<a href="#33-rbac-permissions">RBAC Permissions</a></td></tr>
<tr><td>&emsp;3.4&nbsp;&nbsp;<a href="#34-infrastructure-prerequisites">Infrastructure Prerequisites</a></td></tr>
<tr><td>&emsp;3.5&nbsp;&nbsp;<a href="#35-storage-container-naming-convention">Storage Container Naming Convention</a></td></tr>
<tr><td>&emsp;3.6&nbsp;&nbsp;<a href="#36-encryption-key-requirements">Encryption Key Requirements</a></td></tr>
<tr><td>&emsp;3.7&nbsp;&nbsp;<a href="#37-pre-deployment-checklist">Pre-Deployment Checklist</a></td></tr>
<tr><td>&emsp;3.8&nbsp;&nbsp;<a href="#38-kubernetes-access">Kubernetes Access</a></td></tr>
<tr><td>4.&nbsp;&nbsp;<a href="#4-terraform-configuration">Terraform Configuration</a></td></tr>
<tr><td>&emsp;4.1&nbsp;&nbsp;<a href="#41-deterministic-storage-container-naming">Deterministic Storage Container Naming</a></td></tr>
<tr><td>&emsp;4.2&nbsp;&nbsp;<a href="#42-modules">Modules</a></td></tr>
<tr><td>&emsp;&emsp;4.2.1&nbsp;&nbsp;<a href="#421-traffic-manager-moduletraffic-manager">Traffic Manager (<code>module.traffic-manager</code>)</a></td></tr>
<tr><td>&emsp;&emsp;4.2.2&nbsp;&nbsp;<a href="#422-dr-failover-function-moduledr-failover-function">DR Failover Function (<code>module.dr-failover-function</code>)</a></td></tr>
<tr><td>&emsp;&emsp;4.2.3&nbsp;&nbsp;<a href="#423-tls-certificate-for-global-dr-hostname">TLS Certificate for Global DR Hostname</a></td></tr>
<tr><td>&emsp;&emsp;4.2.4&nbsp;&nbsp;<a href="#424-azure-storage-for-dr">Azure Storage for DR</a></td></tr>
<tr><td>&emsp;&emsp;4.2.5&nbsp;&nbsp;<a href="#425-aks-node-pool-topology">AKS Node Pool Topology</a></td></tr>
<tr><td>&emsp;&emsp;&emsp;4.2.5.1&nbsp;&nbsp;<a href="#4251-node-pools-by-dr-mode">Node Pools by DR Mode</a></td></tr>
<tr><td>&emsp;&emsp;&emsp;4.2.5.2&nbsp;&nbsp;<a href="#4252-why-ui-and-ingest-are-not-created-on-standby">Why UI and Ingest Are Not Created on Standby</a></td></tr>
<tr><td>&emsp;&emsp;&emsp;4.2.5.3&nbsp;&nbsp;<a href="#4253-node-pool-creation-during-promotion">Node Pool Creation During Promotion</a></td></tr>
<tr><td>&emsp;4.3&nbsp;&nbsp;<a href="#43-backend-prerequisites">Backend Prerequisites</a></td></tr>
<tr><td>&emsp;4.4&nbsp;&nbsp;<a href="#44-backend-configuration">Backend Configuration</a></td></tr>
<tr><td>&emsp;4.5&nbsp;&nbsp;<a href="#45-workspace-creation">Workspace Creation</a></td></tr>
<tr><td>&emsp;4.6&nbsp;&nbsp;<a href="#46-workspace-safety-validation">Workspace Safety Validation</a></td></tr>
<tr><td>&emsp;4.7&nbsp;&nbsp;<a href="#47-remote-state-data-flow">Remote State Data Flow</a></td></tr>
<tr><td>&emsp;4.8&nbsp;&nbsp;<a href="#48-module-deployment-matrix">Module Deployment Matrix</a></td></tr>
<tr><td>&emsp;4.9&nbsp;&nbsp;<a href="#49-module-dependency-graph">Module Dependency Graph</a></td></tr>
<tr><td>&emsp;4.10&nbsp;&nbsp;<a href="#410-primary-cluster-deployment">Primary Cluster Deployment</a></td></tr>
<tr><td>&emsp;4.11&nbsp;&nbsp;<a href="#411-secondary-cluster-deployment">Secondary Cluster Deployment</a></td></tr>
<tr><td>5.&nbsp;&nbsp;<a href="#5-dr-failover">DR Failover</a></td></tr>
<tr><td>&emsp;5.1&nbsp;&nbsp;<a href="#51-stage-1-dr-provisioning-and-standby-readiness">Stage 1: DR Provisioning and Standby Readiness</a></td></tr>
<tr><td>&emsp;&emsp;5.1.1&nbsp;&nbsp;<a href="#511-azure-dr-recovery-environment-variables">Azure DR Recovery Environment Variables</a></td></tr>
<tr><td>&emsp;5.2&nbsp;&nbsp;<a href="#52-stage-2-failover---scale-up-humio-and-read-global-snapshot">Stage 2: Failover - Scale up Humio and read global snapshot</a></td></tr>
<tr><td>&emsp;&emsp;5.2.1&nbsp;&nbsp;<a href="#521-secondary-readiness-required-steps">Secondary Readiness Required Steps</a></td></tr>
<tr><td>&emsp;&emsp;5.2.2&nbsp;&nbsp;<a href="#522-dns-architecture-and-traffic-flow">DNS Architecture and Traffic Flow</a></td></tr>
<tr><td>&emsp;&emsp;5.2.3&nbsp;&nbsp;<a href="#523-traffic-routing-during-failover">Traffic Routing During Failover</a></td></tr>
<tr><td>&emsp;&emsp;5.2.4&nbsp;&nbsp;<a href="#524-verify-dr-recovery-succeeded-logs-and-snapshot">Verify DR Recovery Succeeded (logs and snapshot)</a></td></tr>
<tr><td>&emsp;5.3&nbsp;&nbsp;<a href="#53-stage-3-promote-secondary-to-active">Stage 3: Promote Secondary to Active</a></td></tr>
<tr><td>&emsp;&emsp;5.3.1&nbsp;&nbsp;<a href="#531-zero-downtime-promotion-two-phase-apply">Zero-Downtime Promotion (Two-Phase Apply)</a></td></tr>
<tr><td>&emsp;&emsp;5.3.2&nbsp;&nbsp;<a href="#532-traffic-manager-behavior-during-dr">Traffic Manager Behavior During DR</a></td></tr>
<tr><td>&emsp;&emsp;5.3.3&nbsp;&nbsp;<a href="#533-azure_recover_from_-environment-variable-preservation">AZURE_RECOVER_FROM_* Environment Variable Preservation</a></td></tr>
<tr><td>&emsp;5.4&nbsp;&nbsp;<a href="#54-failover-timing-summary">Failover Timing Summary</a></td></tr>
<tr><td>&emsp;&emsp;5.4.1&nbsp;&nbsp;<a href="#541-overview">Overview</a></td></tr>
<tr><td>&emsp;&emsp;5.4.2&nbsp;&nbsp;<a href="#542-failover-timing-breakdown">Failover Timing Breakdown</a></td></tr>
<tr><td>&emsp;&emsp;5.4.3&nbsp;&nbsp;<a href="#543-configuration-variables">Configuration Variables</a></td></tr>
<tr><td>&emsp;&emsp;5.4.4&nbsp;&nbsp;<a href="#544-how-the-holdoff-works">How the Holdoff Works</a></td></tr>
<tr><td>&emsp;&emsp;5.4.5&nbsp;&nbsp;<a href="#545-total-expected-time-detection--function-complete">Total Expected Time (Detection → Function Complete)</a></td></tr>
<tr><td>&emsp;&emsp;5.4.6&nbsp;&nbsp;<a href="#546-post-failover-timeline">Post-Failover Timeline</a></td></tr>
<tr><td>&emsp;&emsp;5.4.7&nbsp;&nbsp;<a href="#547-end-to-end-timeline-summary">End-to-End Timeline Summary</a></td></tr>
<tr><td>&emsp;&emsp;5.4.8&nbsp;&nbsp;<a href="#548-configuring-for-testing-vs-production">Configuring for Testing vs Production</a></td></tr>
<tr><td>6.&nbsp;&nbsp;<a href="#6-additional-resources">Additional Resources</a></td></tr>
</table>


## 1. Proposal

**Objective**

* Provide a clear, repeatable procedure to configure LogScale DR (primary + secondary) with Terraform, validate the secondary is ready, and promote it to active when required.

**Audience**

* DevOps engineers with Azure and Terraform access.

**Scope**

* In scope:
  + Terraform state files and DR-specific variables (`dr`, `primary_remote_state_config`, etc.).
  + Encryption-key synchronization via remote state and Kubernetes secrets.
  + DR environment variables on the HumioCluster (`AZURE_RECOVER_FROM_*`, `ENABLE_ALERTS`, etc.).
* Verification steps, failover flow (Humio pod + snapshot), and promotion from standby to active.
* Out of scope:
  + Foundational Azure networking/bootstrap (VNet, subnets, base AKS cluster, shared DNS/account setup).
  + Automatic replication of LogScale assets (repositories, saved searches, alerts, dashboards, widgets, etc.) between clusters.
  + Automatic synchronization of Kubernetes secrets referenced by the HumioCluster (OAuth/SAML, SMTP/Postmark, ingest tokens, custom application secrets); these must be copied manually as noted later in this guide.
  + Client application changes or reconfiguration of producers/senders beyond pointing them at the global DR FQDN.
  + Detailed DR procedures for non-Azure environments (this guide focuses on Azure Traffic Manager + AKS).

**Success criteria**

* While the secondary runs with `dr="standby"`, the single LogScale pod on the secondary fetches the global snapshot file from the PRIMARY Azure Blob Storage container, as evidenced by DataSnapshotLoader logs.

## 2. Executive Summary

Two clusters are managed via separate Terraform state files:

* Primary (Region A): production, `dr="active"`.
* Secondary (Region B): standby, `dr="standby"`, minimal capacity, reads the primary's Azure Blob Storage container using the exact same encryption key pulled via remote state, and keeps all LogScale pods scaled to zero until a failover/promotion is initiated.

Region flexibility

* You can deploy in any Azure regions supported by your organization, **provided the two regions are an Azure paired region**. Azure Storage VNet service endpoint ACLs only allow cross-region access between paired regions — the secondary's final `terraform apply` will fail with `NetworkAclsValidationFailure` if the primary and secondary are not in a paired region (e.g., `eastus` and `centralus` are **not** paired, but `eastus2` and `centralus` **are**). See [Azure paired regions](https://learn.microsoft.com/en-us/azure/reliability/cross-region-replication-azure#azure-cross-region-replication-pairings-for-all-geographies) for the full list. Update `azure_resource_group_region` in your tfvars, the remote state configuration, and any region-specific references (e.g., Traffic Manager/DNS) to match your chosen regions.

Key features

* Automated encryption key synchronization (no hardcoding). Standby apply requires the primary key (remote state or explicit value).
* Cross-region storage access via primary storage firewall update (secondary NAT GW IP) + primary storage account key from remote state (`AZURE_RECOVER_FROM_ACCOUNTKEY`). Terraform also assigns `Storage Blob Data Reader` to the standby AKS managed identity.
* Alerts toggle automatically via `ENABLE_ALERTS` based on `dr` (`true` for active, `false` for standby).
* Standby keeps Humio operator scaled to 0; Azure Function (or manual) scales the operator to 1 on failover. NodeCount is already set to 1 on the HumioCluster manifest; running `terraform apply` on the secondary automatically resets the operator to 0 replicas when `dr="standby"`.
* Manual, controlled promotion by changing `dr` and applying Terraform.

### 2.1 Key Capabilities

| Feature | Primary (Active) | Secondary (Standby) |
| --- | --- | --- |
| Region | Region A (e.g., centralus) | Region B (e.g., eastus2) |
| Cluster Type | Advanced (full production) | Standby (Humio operator off) |
| Node Pools | All pools per cluster_size (system/digest/ingress/ingest/ui/kafka) | System/digest/ingress/kafka only; **UI and Ingest node pools not created** |
| Humio nodeCount | cluster_size digest count | nodeCount=1 declared, but no pods run until operator is scaled up |
| Humio operator | 1 replica | 0 replicas until failover |
| Replication Factor | Production value | 1 (overridden) |
| Auto Rebalance | Enabled | Disabled |
| Storage Container | `terraform output -raw storage_acct_container_name` | `terraform output -raw storage_acct_container_name` |
| Encryption Key | Generated on first deploy | Pulled from primary state (required for standby apply) |
| Terraform Workspace | `primary` | `secondary` |
| DR Mode | `dr = "active"` | `dr = "standby"` |

---

## 3. Prerequisites

### 3.1 Software Requirements

| Software | Minimum Version | Purpose |
| --- | --- | --- |
| Terraform | >= 1.5.7 | Infrastructure provisioning |
| kubectl | >= 1.27 | Kubernetes cluster management |
| Azure CLI | Latest | Azure authentication and management |
| jq | Latest | JSON processing for verification scripts |

> **Note:** `versions.tf` does not set `required_version` for Terraform, so the minimum version above is a recommended guideline, not an enforced constraint.

**Terraform Providers** (installed automatically by `terraform init`):

| Provider | Version Constraint | Purpose |
| --- | --- | --- |
| `azurerm` | ~>4.21.0 | Azure Resource Manager resources |
| `azapi` | ~>2.8 | Cross-region storage firewall reads (`data.azapi_resource`) and updates (`azapi_update_resource`) |
| `kubernetes` | >=2.38.0 | Kubernetes resources (namespaces, secrets) |
| `helm` | >=2.17.0 | Helm chart deployments (LogScale, operators) |
| `random` | >=3.6.1 | Random name prefixes, encryption key generation |
| `archive` | >=2.4.0 | DR failover function zip packaging |

### 3.2 Azure Account Requirements

* Azure subscription with billing enabled
* Access to two Azure regions that form an **Azure paired region** (e.g., eastus2 and centralus, or westus2 and westcentralus). Storage VNet service endpoint ACLs require paired regions for cross-region access. See [Azure paired regions](https://learn.microsoft.com/en-us/azure/reliability/cross-region-replication-azure#azure-cross-region-replication-pairings-for-all-geographies).
* Azure Functions enabled
* Azure Monitor enabled
* Azure DNS enabled (if managing DNS)
* Azure Traffic Manager enabled

### 3.3 RBAC Permissions

The following Azure RBAC roles are required:

| Role | Purpose |
| --- | --- |
| `Contributor` | Resource creation and management |
| `Storage Blob Data Reader` | Cross-region storage access for DR |
| `Azure Kubernetes Service Cluster Admin Role` | AKS cluster management |
| `DNS Zone Contributor` | DNS record management |
| `Monitoring Contributor` | Alert policies and action groups |

**Automatic RBAC for DR:** When deploying a standby cluster (`dr="standby"`), Terraform automatically creates a "Storage Blob Data Reader" role assignment on the primary storage account for the secondary cluster's AKS managed identity (`azurerm_role_assignment.dr_read_primary_storage`). LogScale still uses shared keys for storage access today, so this role assignment is not required for LogScale authentication, but it is created for parity/visibility and future-proofing.

**Cross-resource-group access:** The standby deployment uses `azapi_update_resource` to patch the primary storage account's firewall rules (adding the secondary NAT Gateway IP and subnets). The deployer identity must have write access (`Contributor` or `Storage Account Contributor`) scoped to the primary storage account's resource group. If primary and secondary are in the same subscription, a subscription-level `Contributor` role covers this automatically.

### 3.4 Infrastructure Prerequisites

The following infrastructure is **created automatically** by `module.azure-core` during deployment:

* Virtual Network with dedicated subnets in each region
* Network Security Groups for internal cluster communication
* NAT Gateway for outbound internet access from private nodes

**User action required before deployment:**

* SSL/TLS certificates available, or plan to use cert-manager (deployed automatically by `module.logscale`)
* Sufficient Azure quota for VM cores, public IPs, and storage accounts in both regions. Verify quota before deploying:

```bash
# Check vCPU quota for a specific VM family in a region
az vm list-usage --location <region> -o table | grep -i "Standard LSv3"
# Check overall vCPU limits
az vm list-usage --location <region> -o table | grep -i "Total Regional vCPUs"
```

* **Availability zone support** varies by region and VM SKU. For example, `Standard_L8s_v3` may support zones `[1, 2, 3]` in one region but only `[1, 3]` in another. Verify zone availability for your chosen VM SKU in each region using `az vm list-skus --location <region> --size <sku> --output table` and set `azure_availability_zones` accordingly in each tfvars file

### 3.5 Storage Container Naming Convention

Storage container names are derived from `resource_name_prefix` with a random component. The storage module constructs names by combining `z<random>-<resource_name_prefix>-logscale` (with dashes stripped for Azure naming rules). The random string is generated once per workspace and stored in Terraform state, so names differ between primary and secondary. Do **not** hardcode or guess these names; always use Terraform outputs.

| Cluster | Container Name Example |
| --- | --- |
| Primary | `terraform output -raw storage_acct_container_name` |
| Secondary | `terraform output -raw storage_acct_container_name` |

### 3.6 Encryption Key Requirements

* Primary generates the encryption key via the `pre-install` module on first deploy
* Secondary receives the key automatically via `terraform_remote_state` (primary mechanism). The `existing_storage_encryption_key` variable is a fallback for environments where remote state is unavailable
* Keys are stored as Kubernetes secrets (`logscale-storage-encryption-key`), never committed to version control
* Same key must be used across both clusters for DR recovery
* The encryption key is passed to LogScale via `AZURE_STORAGE_ENCRYPTION_KEY` environment variable (secretKeyRef)

### 3.7 Pre-Deployment Checklist

* [ ] Terraform backend (Azure Storage state container) accessible from both regions
  + **If not provisioned:** Follow [Section 4 Terraform Configuration](#4-terraform-configuration) to create the backend resources
* [ ] `terraform workspace list` shows `primary` and `secondary` workspaces
* [ ] Azure identity configured and authenticated:

```bash
az account show
terraform version
```

* [ ] Sufficient Azure quota for VM cores, public IPs, and storage accounts in both regions
* [ ] Primary and secondary regions are an [Azure paired region](https://learn.microsoft.com/en-us/azure/reliability/cross-region-replication-azure#azure-cross-region-replication-pairings-for-all-geographies) (required for cross-region storage VNet service endpoint ACLs)
* [ ] Azure Functions and Azure Monitor enabled in the subscription (required for the DR failover function on the standby cluster)
* [ ] For standby deployment: primary encryption key available via remote state or `existing_storage_encryption_key`

### 3.8 Kubernetes Access

Terraform does not require a kubeconfig file — the Kubernetes and Helm providers read AKS credentials directly from `module.azure-kubernetes` outputs. Cluster-specific kubeconfig files are auto-generated on `terraform apply` as `kubeconfig-<aks-cluster-name>.yaml` (git-ignored).

```bash
export KUBECONFIG=$(terraform output -raw kubeconfig_path)
kubectl get nodes
```

## 4. Terraform Configuration

This section covers the Terraform modules, backend setup, and deployment sequence for both primary and secondary clusters.

Key DR mechanisms managed by Terraform:

* **Encryption key synchronization** — the primary generates the key; the secondary copies it via remote state. See [Section 4.2.4](#424-azure-storage-for-dr) for details.
* **Automated failover** — an Azure Function scales the Humio operator from 0 → 1 when the primary becomes unhealthy. See [Section 4.2.2](#422-dr-failover-function-moduledr-failover-function) for the full event chain, timing, and configuration options.
* **`AZURE_RECOVER_FROM_*` environment variables** are set on the standby cluster at provisioning time but only consumed when the LogScale pod starts during failover.

### 4.1 Deterministic Storage Container Naming

Storage account names must be globally unique in Azure. This repo intentionally includes a short random prefix (`random_string.name-modifier`) in `local.resource_name_prefix`, so the exact storage account/container names are:

* **Stable within a state file** (the random prefix is stored in Terraform state)
* **Not knowable in advance** before the first apply

For DR operations, do **not** guess names. Use Terraform outputs in each state:

```bash
terraform output -raw storage_acct_name
terraform output -raw storage_acct_container_name
terraform output -raw storage_acct_blob_endpoint
```

**Important:** The current DR design does **not** require the primary to pre-know the secondary container name for RBAC. The standby cluster reads the primary’s storage details via `primary_remote_state_config` and performs the cross-region firewall update from the standby side (see [Section 4.2.4](#424-azure-storage-for-dr)).

### 4.2 Modules

The following modules and configurations are used for DR infrastructure.

> **Note:** The `module.logscale` (and its nested `module.logscale.module.crds`) is sourced from the GitHub repository (`git::https://github.com/CrowdStrike/logscale-kubernetes.git?ref=main`).

This implementation introduces two new Terraform modules specifically for disaster recovery. These modules automate the critical DR operations that would otherwise require manual intervention.

**Why These Modules Are Needed:**

In a disaster recovery scenario, two things must happen quickly:

1. **Traffic must be redirected** from the failed primary cluster to the healthy secondary cluster
2. **The secondary cluster must start up** and begin serving requests

Without automation, an operator would need to manually update DNS records and scale up Kubernetes deployments - a process that could take 15-30 minutes or more. The modules below reduce this to under 10 minutes with no human intervention.

#### 4.2.1 Traffic Manager (`module.traffic-manager`)

**Purpose:** Provides automatic traffic failover between primary and secondary clusters using Azure Traffic Manager.

When users access your LogScale cluster, they use a single global DNS name (like `logscale.example.com`). This module creates an Azure Traffic Manager that continuously monitors both clusters' health. If the primary cluster becomes unhealthy, Traffic Manager automatically routes all traffic to the secondary cluster - no DNS changes needed, no manual intervention required.

**Deployed on:** Primary (active) cluster only when `manage_traffic_manager = true`

**Key resources created:**

| Resource | Purpose |
| --- | --- |
| `azurerm_traffic_manager_profile` | Manages health-based routing between clusters using Priority routing method |
| `azurerm_traffic_manager_external_endpoint` (primary) | Points to primary cluster's load balancer IP (priority 1) |
| `azurerm_dns_cname_record` | Creates the global hostname CNAME pointing to Traffic Manager (optional - see below) |

**Secondary Endpoint Registration:**

The secondary (standby) cluster automatically registers itself with Traffic Manager using `azapi_resource.traffic_manager_secondary_endpoint`. This resource:

* Is created inside `module "dr-failover-function"` (only when `dr = "standby"`) — must be removed from Terraform state before promotion to preserve it in Azure (see [Section 5.3.2](#532-traffic-manager-behavior-during-dr))
* Adds the secondary cluster's load balancer IP as a priority 2 endpoint
* Requires no manual configuration - the standby cluster discovers the Traffic Manager profile from the primary's remote state

This approach eliminates the need for the primary cluster to know the secondary's IP address in advance, simplifying the deployment sequence.

**Traffic Manager Resource Architecture:**

```mermaid
graph TD
    subgraph PRIMARY ["Primary Cluster (dr=active)"]
        TM["Traffic Manager Profile<br/>*.trafficmanager.net<br/>Priority routing"]:::tm
        EP1["Primary Endpoint<br/>Priority 1 — Primary LB IP"]:::primary
        CNAME["DNS CNAME Record<br/>(optional — skip if DNS external)"]:::dns
        TM --- EP1
        TM --- CNAME
    end

    subgraph SECONDARY ["Secondary Cluster (dr=standby)"]
        EP2["Secondary Endpoint<br/>Priority 2 — Secondary LB IP<br/>(azapi_resource)"]:::secondary
    end

    subgraph EXTDNS ["External DNS Provider"]
        DNS["global-hostname.your-zone.com<br/>CNAME → global-hostname.trafficmanager.net"]:::dns
    end

    EP2 -.->|"registers via<br/>primary remote state"| TM
    DNS -.->|resolves to| TM

    classDef tm fill:#dae8fc,stroke:#6c8ebf,color:#000
    classDef primary fill:#d5e8d4,stroke:#82b366,color:#000
    classDef secondary fill:#fff2cc,stroke:#d6ae22,color:#000
    classDef dns fill:#e1d5e7,stroke:#9673a6,color:#000
```

**DNS Configuration Options:**

The root DNS zone for your global LogScale hostname can be hosted anywhere — Azure DNS, AWS Route 53, Cloudflare, or any other DNS provider. Traffic Manager uses its own `*.trafficmanager.net` domain; you only need a CNAME record in your DNS provider pointing to the Traffic Manager FQDN.

| Scenario | `traffic_manager_create_dns_record` | `traffic_manager_dns_zone_resource_group` | Action Required |
| --- | --- | --- | --- |
| DNS hosted in Azure DNS | `true` | Resource group name | Module creates CNAME automatically |
| DNS hosted elsewhere | `false` | `""` (empty) | Create CNAME manually in your DNS provider |

When DNS is hosted outside Azure, set:

```hcl
traffic_manager_dns_zone_name           = "example.com"         # Still required — used for TM host header
traffic_manager_dns_zone_resource_group = ""                    # No Azure DNS zone
traffic_manager_create_dns_record       = false                 # Skip Azure DNS CNAME creation
```

Then create a CNAME record in your DNS provider:

| Record Type | Name | Value | TTL |
| --- | --- | --- | --- |
| CNAME | `<global_logscale_hostname>.<zone>` | `<global_logscale_hostname>.trafficmanager.net` | 60 |

> `traffic_manager_dns_zone_name` is always required even when DNS is external — Traffic Manager uses it as the host header in health probes so the ingress controller can route the request correctly.

**Traffic Manager Priority Routing:**

```mermaid
flowchart TD
    subgraph DNS ["DNS Resolution"]
        REQ["Client Request"] --> EDNS["External DNS<br/>&lt;global_hostname&gt;.&lt;dns_zone&gt;"]
        EDNS -->|"CNAME"| TM["Traffic Manager<br/>&lt;global_hostname&gt;.trafficmanager.net"]
    end

    subgraph PROFILE ["Traffic Manager Profile"]
        TM --> HC{"Health Check<br/>GET /api/v1/status<br/>Host: &lt;global_hostname&gt;.&lt;dns_zone&gt;"}
        HC -->|"Every 30s"| EP1["Primary Endpoint<br/>Priority 1"]
        HC -->|"Every 30s"| EP2["Secondary Endpoint<br/>Priority 2"]
        EP1 -->|"3 failures = Degraded"| PS{"Primary<br/>Status?"}
        EP2 -->|"3 failures = Degraded"| SS{"Secondary<br/>Status?"}
    end

    PS -->|"Online"| ROUTE_P["Route to Primary"]
    PS -->|"Degraded"| FC{"Failover<br/>Check"}
    FC -->|"Secondary Online"| ROUTE_S["Route to Secondary"]
    FC -->|"Both Degraded"| NONE["No Healthy Endpoint"]

    ROUTE_P --> P_CLUSTER
    ROUTE_S --> S_CLUSTER

    subgraph P_CLUSTER ["Primary Cluster"]
        P_IP["Public IP"] --> P_ING["Ingress Controller"] --> P_POD["LogScale Pods"]
    end

    subgraph S_CLUSTER ["Secondary Cluster"]
        S_IP["Public IP"] --> S_ING["Ingress Controller"] --> S_POD["LogScale Pods"]
    end

    style DNS fill:#fffff0,stroke:#ccc
    style PROFILE fill:#fffff0,stroke:#ccc
    style P_CLUSTER fill:#fffff0,stroke:#ccc
    style S_CLUSTER fill:#fffff0,stroke:#ccc
    style TM fill:#dae8fc,stroke:#6c8ebf
    style HC fill:#fff2cc,stroke:#d6ae22
    style EP1 fill:#d5e8d4,stroke:#82b366
    style EP2 fill:#e1d5e7,stroke:#9673a6
    style FC fill:#fce4ec,stroke:#c62828
    style ROUTE_P fill:#d5e8d4,stroke:#82b366
    style ROUTE_S fill:#d5e8d4,stroke:#82b366
    style NONE fill:#f8cecc,stroke:#b85450
```

**Priority Routing Logic:**

| Primary Status | Secondary Status | Traffic Routed To |
| --- | --- | --- |
| Online | Online | Primary (Priority 1) |
| Online | Degraded | Primary (Priority 1) |
| Degraded | Online | Secondary (Priority 2) |
| Degraded | Degraded | No healthy endpoint |

**Expected Profile Status During Normal Operations:**  
When the secondary cluster is in standby mode (`dr="standby"`), the Traffic Manager **profile** will show a status of **"Degraded"**. This is **expected and correct behavior**, not an error.  
**Why this happens:**  
- The secondary cluster's `humio-operator` is scaled to 0 replicas (standby mode)  
- No LogScale pods are running on the secondary cluster  
- The secondary endpoint fails health checks and shows "Degraded"  
- Traffic Manager marks the overall profile as "Degraded" when any endpoint is unhealthy  

**What you should see:**

| Component | Expected Status | Notes |
|-----------|-----------------|-------|
| Primary endpoint | **Online** | Actively serving traffic |
| Secondary endpoint | **Degraded** | Expected - standby mode, no LogScale pods |
| Profile status | **Degraded** | Expected - reflects secondary's standby state |
| Traffic routing | **Working** | Routes to primary (highest priority Online endpoint) |

**Verification:** Despite the "Degraded" profile status, traffic routes correctly:
```bash
# Global DR FQDN should return HTTP 200
curl -sk https://<global_logscale_hostname>.<zone>/api/v1/status
# DNS resolves to primary IP
dig +short <global_logscale_hostname>.<zone>
# Returns: <global_logscale_hostname>.trafficmanager.net → <primary-ip>
```

**When to be concerned:** Only if the **primary** endpoint shows "Degraded" while the primary cluster should be healthy. This indicates an actual issue requiring investigation.

**Health Check Configuration (production defaults):**

| Setting | Value | Description |
| --- | --- | --- |
| Protocol | HTTPS | Secure health probes |
| Port | 443 | Standard HTTPS port |
| Path | `/api/v1/status` | LogScale health endpoint |
| Interval | 30 seconds | Probe frequency |
| Timeout | 10 seconds | Max wait for response |
| Tolerated Failures | 3 | Failures before marking Degraded |
| Host Header | `<global_logscale_hostname>.<zone>` | Required for ingress routing (derived from `traffic_manager_dns_zone_name`) |

> The Interval, Timeout, and Tolerated Failures values are configurable via `traffic_manager_health_check_*` variables. For faster detection during testing, see [Section 5.4.3](#543-configuration-variables).

**Failover Timing:**

* Detection: ~90 seconds (3 failures × 30s interval)
* DNS propagation: ~60 seconds (TTL)
* **Total failover time: ~2-3 minutes**

#### 4.2.2 DR Failover Function (`module.dr-failover-function`)

**Purpose:** Automatically starts the LogScale application on the secondary cluster when the primary fails.

 The secondary cluster runs in a minimal "standby" state to save costs - the Humio operator is scaled to zero, so no LogScale pods are running. When the primary cluster fails, this module's Azure Function automatically scales up the Humio operator, which then starts the LogScale pod to recover from the primary's data. This happens automatically, triggered by the same health check that Traffic Manager uses.

**Deployed on:** Secondary (standby) cluster only when `dr = "standby"` and `dr_failover_function_enabled = true`

**Key resources created:**

| Resource | Purpose |
| --- | --- |
| `azurerm_service_plan` | Elastic Premium (EP1) plan with VNet integration for reliable AKS API connectivity |
| `azurerm_subnet` (core module) | Delegated subnet (`{prefix}-s-drfunc`) for Function App VNet integration |
| `azurerm_subnet_nat_gateway_association` (core module) | Routes function outbound traffic through NAT gateway for deterministic egress IP |
| `azurerm_linux_function_app` | Python 3.11 function that scales the Humio operator |
| `azurerm_role_assignment` | Grants the function "AKS Cluster Admin" role to manage deployments and "Traffic Manager Contributor" to disable the primary endpoint after failover |
| `azurerm_monitor_action_group` | Connects the alert to the function |
| `azurerm_monitor_metric_alert` | Fires when primary Traffic Manager endpoint becomes unhealthy |
| `azurerm_storage_account` | Storage account for Function App (deployed in same region as Function App) |

**Metric Alert Configuration:**

The metric alert monitors the health state of the primary Traffic Manager external endpoint:

| Setting | Value | Description |
| --- | --- | --- |
| Metric Namespace | `Microsoft.Network/trafficManagerProfiles` | Traffic Manager profile metrics |
| Metric Name | `ProbeAgentCurrentEndpointStateByProfileResourceId` | Endpoint health state (1=healthy, 0=unhealthy) |
| Aggregation | `Maximum` | Use maximum value in evaluation window |
| Operator | `LessThan` | Alert when value drops below threshold |
| Threshold | `1` | Fires when endpoint is unhealthy (state < 1) |
| Frequency | `PT1M` | Evaluate every 1 minute |
| Window Size | `PT1M` | Evaluate over 1-minute window |
| Auto-mitigate | `false` | Fire on every evaluation cycle while condition persists (required for holdoff logic) |
| Skip metric validation | `true` | Allows alert creation even if the metric is temporarily unavailable |

**Implementation notes:**
- The alert scopes to the Traffic Manager **profile** and fires when the maximum endpoint health state drops below 1 (any endpoint unhealthy). No `EndpointName` dimension filter is used because Azure does not reliably populate this dimension in metric data, causing filtered alerts to never fire.
- `auto_mitigate = false` is required so the alert fires on every 1-minute evaluation cycle while the condition persists. The function's holdoff logic (`PRE_FAILOVER_FAILURE_SECONDS`, default 180s) depends on repeated invocations to confirm prolonged failure before executing failover. With auto-mitigate enabled (default), Azure fires the action group only once per incident, which would prevent the holdoff from ever being satisfied.
- The alert fires when ANY endpoint in the profile is unhealthy (max < 1). This is acceptable because the secondary endpoint is expected to be Degraded (no LogScale pods in standby mode), and the metric max=1 when the primary is healthy. The metric only reaches max=0 when the primary is also unhealthy.

**How it works:**

```mermaid
flowchart LR
    A["Primary Fails"] --> B["Traffic Manager"]
    B --> C["Monitor Alert"]
    C --> D["Azure Function"]
    D --> E["Operator 0→1"]
    E --> F["LogScale Starts"]
    F --> G{{"Primary Snapshot"}}
    G --> H["Secondary Active"]

    style A fill:#f8cecc,stroke:#b85450
    style B fill:#dae8fc,stroke:#6c8ebf
    style C fill:#fff2cc,stroke:#d6ae22
    style D fill:#e1d5e7,stroke:#9673a6
    style E fill:#dae8fc,stroke:#6c8ebf
    style F fill:#dae8fc,stroke:#6c8ebf
    style G fill:#fff2cc,stroke:#d6ae22
    style H fill:#d5e8d4,stroke:#82b366
```

**Failover chain timing:**

| Stage | Duration |
| --- | --- |
| Traffic Manager detection | ~30-60 seconds |
| Azure Monitor alert evaluation | ~60 seconds |
| Pre-failover validation (configurable) | ~180 seconds (default) |
| Azure Function execution | ~10-20 seconds |
| **Total (detection → function complete)** | **~4-5 minutes** |

**Configuration options (in tfvars):**

| Variable | Default | Description |
| --- | --- | --- |
| `dr_failover_function_location` | `null` | Azure region override for Function App deployment. If not set, defaults to the resource group region. Useful when the primary region lacks quota for the Function App. |
| `dr_failover_function_sku` | `EP1` | SKU for the Function App Service Plan. **EP1 is required** for VNet integration (see below). Options: `EP1`/`EP2`/`EP3` (Premium). |

For timing and retry variables (`pre_failover_failure_seconds`, `cooldown_seconds`, `max_retries`), see [Section 5.4.3](#543-configuration-variables).

**Function App SKU — Why EP1 (Elastic Premium) is Required:**

The DR failover function **must** use an Elastic Premium plan (EP1 or higher) because it requires VNet integration to reach the AKS API server. Consumption (Y1) and Basic plans do NOT support VNet integration.

**Why VNet integration is necessary:** When AKS is configured with `authorizedIpRanges`, only traffic from known IPs can reach the Kubernetes API server. Consumption (Y1) plan functions run on shared Azure infrastructure with unpredictable outbound IPs. Even though Azure exposes `possibleOutboundIpAddresses`, the actual egress IP can fall outside this set, causing `ConnectTimeoutError` when the function tries to connect to the AKS API. With EP1 and VNet integration, all function outbound traffic routes through a dedicated subnet and NAT gateway, providing a single deterministic outbound IP that is already in the AKS `authorizedIpRanges`.

| SKU | VNet Support | Use Case |
| --- | --- | --- |
| `EP1` (default) | Yes | **Required.** VNet integration for reliable AKS API connectivity |
| `EP2`/`EP3` | Yes | Higher compute if EP1 is insufficient |
| `Y1` (Consumption) | **No** | **Will not work** with AKS `authorizedIpRanges` — outbound IPs are unpredictable |
| `B1`/`B2`/`B3` (Basic) | **No** | **Will not work** — no VNet integration support |

**Checking Azure Quota:**

If deployment fails with quota errors, check available ElasticPremium quota:

```bash
# Check ElasticPremium quota (for EP1/EP2/EP3)
az vm list-usage --location <region> -o table | grep -i elastic
```

**Cross-Region Deployment:**

The Function App can be deployed to a different Azure region than the AKS cluster if quota constraints prevent deployment in the primary region. This is configured using the `dr_failover_function_location` variable:

```hcl
# Deploy Function App to westus when centralus lacks EP1 quota
dr_failover_function_location = "westus"
```

**Why this works:** The Azure Function communicates with AKS via Azure's control plane API (ARM), not the pod network. The Function App's Managed Identity is granted the "Azure Kubernetes Service Cluster Admin Role" scoped to the AKS cluster resource, which works regardless of the Function App's region. When deployed cross-region, the function still uses VNet integration in the target region (a separate subnet and NAT gateway would be needed there).

**Networking Architecture:**

The function app uses VNet integration to ensure a deterministic outbound IP for AKS API access:

```
Function App (EP1)
    │
    ▼
Delegated Subnet ({prefix}-s-drfunc, 172.16.7.0/24)
  delegation: Microsoft.Web/serverFarms
  service_endpoints: Microsoft.Storage
    │
    ▼
NAT Gateway (shared with AKS subnets)
    │
    ▼
NAT Gateway Public IP ──→ already in AKS authorizedIpRanges
```

Key networking details:

| Component | Description |
| --- | --- |
| Subnet | `{prefix}-s-drfunc` (`172.16.7.0/24`) — delegated to `Microsoft.Web/serverFarms` |
| NAT Gateway | Associated with the function subnet; all outbound traffic exits via the NAT GW public IP |
| `WEBSITE_VNET_ROUTE_ALL` | Set to `"1"` to route ALL outbound traffic through VNet, not just RFC1918 ranges. Without this, calls to the public AKS API endpoint bypass the VNet and use unpredictable shared IPs |
| Service Endpoint | `Microsoft.Storage` on the subnet enables the function to access its storage account through the VNet |
| AKS access | The NAT gateway's public IP is already in the AKS `authorizedIpRanges` — no separate IP patching is needed |

**Security:** The Function App is locked down so only Azure Monitor can invoke it — all inbound traffic is denied by default (`ip_restriction_default_action = "Deny"`) except the `ActionGroup` service tag. HTTPS and TLS 1.2 are enforced, FTP is disabled, and the HTTP trigger requires a function-level key. SCM (deployment) access is similarly restricted. See `modules/azure/dr-failover-function/main.tf` for the full configuration.

#### 4.2.3 TLS Certificate for Global DR Hostname

When DR is enabled, users access LogScale via the global DR hostname (e.g., `<global_hostname>.<dns_zone>`) rather than the cluster-specific Azure FQDN. The TLS certificate must include both hostnames as Subject Alternative Names (SANs) for HTTPS to work without certificate warnings.

**How it works:**

The `ingress_extra_hostnames` variable in `main.tf` is dynamically constructed when DR is enabled:

```hcl
ingress_extra_hostnames = var.dr != "" && var.global_logscale_hostname != "" && var.traffic_manager_dns_zone_name != "" ? [
  "${var.global_logscale_hostname}.${var.traffic_manager_dns_zone_name}"
] : []
```

This value flows through the `logscale-kubernetes` module to:

1. **Ingress TLS block**: Adds the global hostname to the `hosts` list
2. **cert-manager ingress-shim**: Automatically creates a Certificate with all hosts from the ingress TLS section

**Certificate creation flow:**

```mermaid
flowchart LR
    A["main.tf"] -->|"ingress_extra_hostnames"| B["logscale-kubernetes"]
    B -->|"hosts in TLS block"| C["Ingress Resource"]
    C -->|"cert-manager annotation"| D["cert-manager"]
    D -->|"creates Certificate"| E["TLS Certificate"]
    E -->|"includes both SANs"| F["K8s TLS Secret"]

    style A fill:#f5f5f5,stroke:#666
    style B fill:#dae8fc,stroke:#6c8ebf
    style C fill:#dae8fc,stroke:#6c8ebf
    style D fill:#e1d5e7,stroke:#9673a6
    style E fill:#d5e8d4,stroke:#82b366
    style F fill:#d5e8d4,stroke:#82b366
```

**Resulting certificate SANs:**

| SAN | Source |
| --- | --- |
| `<prefix>.<region>.cloudapp.azure.com` | `logscale_public_fqdn` (cluster-specific) |
| `<global_hostname>.<dns_zone>` | `ingress_extra_hostnames` (global DR) |

**Verification:**

```bash
# Check certificate includes both hostnames
kubectl get certificate <fqdn> -n logging -o jsonpath='{.spec.dnsNames}'
# Expected: ["<cluster-fqdn>","<global_hostname>.<dns_zone>"]
# Verify certificate is valid
kubectl get certificate <fqdn> -n logging -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}'
# Expected: True
# Test HTTPS on global hostname
curl -s -o /dev/null -w "%{http_code}" "https://<global_hostname>.<dns_zone>/api/v1/status"
# Expected: 200
```

**Note:** No changes to `logscale-kubernetes` are required. The existing `ingress_extra_hostnames` variable and cert-manager's ingress-shim feature handle this automatically.

#### 4.2.4 Azure Storage for DR

This section covers how LogScale authenticates to Azure Blob Storage and how the storage firewall is configured so both clusters can access the primary's data during DR recovery.

##### Authentication

LogScale authenticates to Azure Blob Storage using a **storage account access key** (Azure Workload Identity is not supported by LogScale at the moment). Both the access key and a LogScale-level encryption key are stored in a Kubernetes secret and injected into pods as environment variables.

On the **primary** cluster, the encryption key is randomly generated at first deploy and the storage account key comes from the storage account itself. On the **secondary** cluster, Terraform copies both keys from the primary's Terraform state (via `terraform_remote_state`) so the secondary can authenticate to and decrypt the primary's blob data. If remote state is unavailable, the keys can be supplied manually via `existing_storage_encryption_key` and `azure_recover_from_accountkey` variables. Terraform validates at plan time that a standby deployment has both keys.

```mermaid
flowchart TB
    subgraph PRIMARY["Primary Cluster"]
        P_TF["Terraform"] -->|"generates random<br/>encryption key"| P_SEC["K8s Secret"]
        P_TF -->|"reads storage<br/>account key"| P_SEC
        P_TF -->|"exports keys via<br/>Terraform state outputs"| P_STATE["Primary<br/>Terraform State"]
    end

    subgraph SECONDARY["Secondary Cluster (dr=standby)"]
        S_TF["Terraform"] -->|"reads primary keys<br/>via remote state"| P_STATE
        S_TF -->|"creates secret with<br/>primary's keys"| S_SEC["K8s Secret"]
        S_SEC -->|"AZURE_STORAGE_ACCOUNTKEY<br/>AZURE_STORAGE_ENCRYPTION_KEY<br/>AZURE_RECOVER_FROM_*"| S_POD["LogScale Pod"]
    end

    S_POD -->|"key-based auth +<br/>decrypt with primary's<br/>encryption key"| BLOB["Primary<br/>Blob Storage"]

    style PRIMARY fill:#e6f3ff,stroke:#0066cc
    style SECONDARY fill:#fff3e6,stroke:#cc6600
    style BLOB fill:#d4edda,stroke:#28a745
```

The pod receives five storage-related environment variables: `AZURE_STORAGE_ACCOUNTNAME`, `AZURE_STORAGE_ACCOUNTKEY`, `AZURE_STORAGE_BUCKET`, `AZURE_STORAGE_ENDPOINT_BASE`, and `AZURE_STORAGE_ENCRYPTION_KEY`. The account name, bucket, and endpoint are set directly; the two keys come from the Kubernetes secret. On the secondary, additional `AZURE_RECOVER_FROM_*` environment variables point LogScale to the primary's storage account for snapshot recovery.

##### Storage Firewall and Cross-Region Access

> **Important: Azure Paired Region Requirement**
>
> The storage firewall uses VNet service endpoint ACLs (`virtualNetworkRules`) to allow the secondary cluster's subnets to access the primary's storage account. Azure only permits these cross-region VNet ACLs between **paired regions**. If your primary and secondary are not in a paired region, the secondary's final `terraform apply` will fail with:
>
> ```
> NetworkAclsValidationFailure: Microsoft.Storage resources in <primary-region> cannot be
> ACL-ed to virtual network in <secondary-region>. Only resources in <secondary-region>,
> <paired-region> can be ACL-ed to virtual networks in <secondary-region>.
> ```
>
> **Example:** `eastus` and `centralus` are **not** paired (deploy will fail). `eastus2` and `centralus` **are** paired (deploy succeeds). See [Azure paired regions](https://learn.microsoft.com/en-us/azure/reliability/cross-region-replication-azure#azure-cross-region-replication-pairings-for-all-geographies) for the full list.

The primary storage account has a firewall that only allows traffic from specific IP addresses. Both clusters write firewall rules to this account — and because Azure replaces the entire `ipRules` array on every update, each side must merge existing rules with its own to avoid dropping the other's entries.

```mermaid
flowchart TB
    subgraph PRIMARY["Primary Cluster (dr=active)"]
        P_SRC["Admin IPs (from tfvars)<br/>+ Secondary AKS outbound IPs<br/>(from remote state)"]
    end

    subgraph SECONDARY["Secondary Cluster (dr=standby)"]
        S_SRC["Live firewall rules (Azure API read)<br/>+ Own AKS outbound IPs"]
    end

    subgraph STORAGE["Primary Storage Account"]
        FW["Firewall ipRules<br/><i>(merged list of all allowed IPs)</i>"]
    end

    P_SRC -->|"terraform apply<br/>sets network_rules"| FW
    FW -->|"live API read<br/>(avoids stale state)"| S_SRC
    S_SRC -->|"writes merged<br/>ruleset back"| FW

    style PRIMARY fill:#e6f3ff,stroke:#0066cc
    style SECONDARY fill:#fff3e6,stroke:#cc6600
    style STORAGE fill:#d4edda,stroke:#28a745,stroke-width:2px
```

**How it works:**

- **Primary** merges admin IPs (from `ip_ranges_allowed_storage_account_access` in tfvars) with the secondary's AKS outbound IPs (read via remote state) and sets them as storage firewall rules. On the first deploy before the secondary exists, the secondary IPs are empty.
- **Secondary** reads the primary storage firewall's **current live** rules via the Azure API (not remote state, which can be stale), merges them with its own AKS outbound IPs, and writes the combined ruleset back.
- **RBAC**: Terraform also grants the secondary AKS identity `Storage Blob Data Reader` on the primary storage account for future-proofing (LogScale uses shared keys today).

> The primary uses remote state instead of a live API read because reading its own storage firewall would create a Terraform dependency cycle. AKS pods egress through the load balancer IPs, not the NAT gateway.

##### Recovery-Time Data Flow

At recovery time, the secondary LogScale pod authenticates to the **primary** storage account using the storage account key and reads the global snapshot:

```mermaid
flowchart LR
    POD["Secondary<br/>LogScale Pod"] -->|"AZURE_RECOVER_FROM_ACCOUNTKEY<br/>(storage account key)"| FW["Storage Firewall<br/>ipRules check"]
    FW -->|"AKS outbound IP<br/>is allowed"| BLOB["Primary<br/>Blob Container"]
    BLOB -->|"Read global<br/>snapshot"| POD

    style FW fill:#fff3cd,stroke:#856404
    style BLOB fill:#d4edda,stroke:#28a745
```

**Operational notes:**

- `ip_ranges_allowed_storage_account_access` in tfvars controls which admin IPs can access the storage account directly (Portal, CLI, DR testing).
- **Deploy primary first, then secondary.** The secondary patches the primary storage firewall on its first apply — no re-apply of the primary is needed.

See [Section 4](#4-terraform-configuration) for backend, workspace, remote state configuration, and the full deployment commands.


#### 4.2.5 AKS Node Pool Topology

This section explains the AKS node pool configuration differences between active (primary) and standby (secondary) clusters.

##### 4.2.5.1 Node Pools by DR Mode

| Node Pool | Primary (`dr="active"`) | Secondary (`dr="standby"`) | Purpose |
| --- | --- | --- | --- |
| **System** | Deployed | Deployed | AKS system components |
| **Digest** | Deployed | Deployed | Core LogScale processing (queries, indexing) |
| **Kafka** | Deployed | Deployed | Kafka broker nodes for message queue |
| **Ingress** | Deployed | Deployed | Load balancer and ingress controller |
| **UI** | **Not created** when `dr="standby"` | **Not created** | Web UI serving |
| **Ingest** | **Not created** when `dr="standby"` | **Not created** | High-volume data ingestion |

**Node Pool Creation Logic:**

The UI and Ingest node pools use the following Terraform count condition:

```hcl
# UI node pool (logscale-ui-node-pool.tf)
count = var.dr != "standby" && contains(["dedicated-ui", "advanced"], var.logscale_cluster_type) ? 1 : 0
# Ingest node pool (logscale-ingest-node-pool.tf)
count = var.dr != "standby" && contains(["advanced"], var.logscale_cluster_type) ? 1 : 0
```

This means:

* **Primary (`dr="active"` or `dr=""`)**: UI and Ingest node pools are created based on `logscale_cluster_type`
* **Standby (`dr="standby"`)**: UI and Ingest node pools are **never created**, regardless of `logscale_cluster_type`
* **After promotion to `dr="active"`**: UI and Ingest node pools are created automatically by Terraform

##### 4.2.5.2 Why UI and Ingest Are Not Created on Standby

The standby cluster intentionally excludes UI and Ingest node pools at the infrastructure level for several reasons:

1. **Cost optimization**: Azure VM costs are eliminated for UI and Ingest node pools until failover
2. **Minimal footprint**: Single digest pod handles all functions during initial failover
3. **Automatic scale-up**: Node pools are created during promotion via `terraform apply`, not maintained idle
4. **Resource efficiency**: No idle VMs consuming compute resources or incurring costs
5. **Consistent with OCI**: Matches the DR implementation pattern used in the OCI LogScale deployment

##### 4.2.5.3 Node Pool Creation During Promotion

When promoting a standby cluster to active (`dr="standby"` → `dr="active"`), Terraform automatically:

1. Creates the UI node pool (if `logscale_cluster_type` includes "dedicated-ui" or "advanced")
2. Creates the Ingest node pool (if `logscale_cluster_type` is "advanced")
3. Creates associated NSGs and security rules for each new node pool
4. Associates the new subnets with their respective NSGs

**Expected time**: Node pool creation typically takes 5-10 minutes per pool, depending on Azure region and VM availability.

**Note**: The HumioCluster `nodeCount` and pod scheduling will wait for the node pools to become ready before scheduling UI and Ingest pods.

This section covers backend setup, workspace management, remote state data flow, and the deployment sequence for both primary and secondary clusters.

This implementation uses two separate Terraform workspaces (`primary` and `secondary`) within the same Azure Blob Storage backend. This is a simplified approach that allows the secondary cluster to read the primary cluster's outputs (such as the storage account encryption key, storage account name, and storage access credentials) directly via `data.terraform_remote_state`, without requiring manual key exchange or an external secrets manager. Both workspaces share the same backend storage account, so cross-workspace state access works out of the box.

The DR deployment uses **separate Terraform state files** for primary and secondary clusters. Both state files are stored in the same Azure Blob Storage backend but isolated by workspace name.

### 4.3 Backend Prerequisites

Create the Azure Storage resources for Terraform state **if they do not already exist**:

```bash
# 1. Create Resource Group for Terraform state
az group create --name terraform-state-rg --location centralus
# 2. Create Storage Account (name must be globally unique, 3-24 chars, lowercase alphanumeric)
az storage account create \
--name <unique_storage_account_name> \
--resource-group terraform-state-rg \
--location centralus \
--sku Standard_LRS \
--encryption-services blob \
--allow-blob-public-access false \
--min-tls-version TLS1_2
# 3. Create Blob Container for state files
az storage container create \
--name tfstate \
--account-name <storage_account_name>
```

### 4.4 Backend Configuration

This repo uses partial backend configuration. Start with the example templates and copy them to your environment-specific backend configs:

```bash
cp backend-configs/example-primary.hcl backend-configs/production-primary.hcl
cp backend-configs/example-secondary.hcl backend-configs/production-secondary.hcl
```

**Important:** The values in the example files are **commented out**. After copying, you must **uncomment** the lines and **update** all four variables with your actual values. The HCL snippets below are examples only — every variable is required for backend initialization to succeed.

| Variable | Purpose |
| --- | --- |
| `resource_group_name` | Azure Resource Group that contains the Terraform state Storage Account (created in [Section 4.3](#43-backend-prerequisites)) |
| `storage_account_name` | Name of the Azure Storage Account used to store Terraform state files (must be globally unique) |
| `container_name` | Blob container within the Storage Account that holds the `.tfstate` files |
| `key` | Name of the state file blob. Each cluster uses a unique key for full state isolation. |
| `encrypt` | Enable encryption at rest for the state file (recommended: `true`). Present in the example templates but optional. |

Example `backend-configs/production-primary.hcl` (after uncommenting and updating):

```hcl
resource_group_name  = "terraform-state-rg"
storage_account_name = "<your_storage_account_name>"
container_name       = "tfstate"
key                  = "logscale-azure-primary.tfstate"
encrypt              = true
```

Example `backend-configs/production-secondary.hcl` (after uncommenting and updating):

```hcl
resource_group_name  = "terraform-state-rg"
storage_account_name = "<your_storage_account_name>"
container_name       = "tfstate"
key                  = "logscale-azure-secondary.tfstate"
encrypt              = true
```

**State File Layout:** Each cluster uses a distinct state file key, ensuring complete state isolation:

| Cluster | Backend Config | State File Key |
| --- | --- | --- |
| Primary | `production-primary.hcl` | `logscale-azure-primary.tfstate` |
| Secondary | `production-secondary.hcl` | `logscale-azure-secondary.tfstate` |

### 4.5 Workspace Creation

Each cluster uses a separate Terraform workspace. The workspace names used below (`primary` and `secondary`) are illustrative — you can choose any names that suit your environment (e.g., `prod-eastus`, `dr-westus`). Whatever names you pick, they must match the `workspace_name` value in the corresponding tfvars file. Workspaces must be created **after** `terraform init` (the backend must be initialized before workspace commands are available).

**Important:** `terraform init` is run once per backend configuration. To switch between primary and secondary state files, use `terraform init -backend-config=<config> -reconfigure`. The `-reconfigure` flag tells Terraform to re-initialize the backend with the new config without migrating state.

**First-time setup (create workspaces):**

```bash
# 1. Initialize with primary backend config (first time only)
terraform init -backend-config=backend-configs/production-primary.hcl

# 2. Create the primary workspace (only needed once)
terraform workspace new primary

# 3. Switch to secondary backend config
terraform init -backend-config=backend-configs/production-secondary.hcl

# 4. Create the secondary workspace (only needed once)
terraform workspace new secondary
```

**Switching between clusters terraform workspaces:**

```bash
# Switch to primary cluster
terraform workspace select primary

# Switch to secondary cluster
terraform workspace select secondary
```

### 4.6 Workspace Safety Validation

A safety mechanism prevents applying the wrong tfvars file against the wrong workspace. Each tfvars file includes a `workspace_name` variable, and a `precondition` on a `terraform_data` resource checks that this value matches the current `terraform.workspace` at plan/apply time.

**Note:** If `workspace_name` is left empty (`""`), the guardrail is bypassed and no workspace validation occurs.

**primary-centralus.tfvars:**

```hcl
workspace_name = "primary"
dr = "active"
# ... other variables
```

**secondary-eastus2.tfvars:**

```hcl
workspace_name = "secondary"
dr = "standby"
# ... other variables
```

If the current workspace does not match the `workspace_name` in the tfvars file, Terraform will fail with an error:

```none
WORKSPACE MISMATCH - EXECUTION BLOCKED

Current workspace: 'default'
tfvars workspace:  'secondary'

Fix: terraform workspace select secondary
     OR use the correct tfvars file for 'default' workspace
```

This prevents accidentally applying primary configuration to the secondary cluster or vice versa (e.g., running `terraform apply -var-file=primary.tfvars` while in the `secondary` workspace).

**Additional validation checks** (`validation.tf` also enforces):

| Check | Condition | Error if violated |
| --- | --- | --- |
| `dr_routing_requires_dr_mode` | `dr_use_dedicated_routing=false` requires `dr` to be non-empty | Non-DR clusters always use dedicated routing |
| `standby_requires_remote_state` | `dr="standby"` requires `primary_remote_state_config` to be set | Remote state config needed to sync encryption keys |
| `traffic_manager_requires_active_mode` | `manage_traffic_manager=true` requires `dr="active"` | Only the active cluster should manage Traffic Manager |
| `traffic_manager_requires_zone_config` | `manage_traffic_manager=true` requires `traffic_manager_dns_zone_name` to be non-empty | Zone name needed for Traffic Manager host header |
| `traffic_manager_dns_record_requires_resource_group` | `traffic_manager_create_dns_record=true` requires `traffic_manager_dns_zone_resource_group` | Resource group needed to create Azure DNS CNAME |
| `kubeapi_no_wildcard` | Warns if `ip_ranges_allowed_to_kubeapi` contains `0.0.0.0/0` | Kubernetes API exposed to the internet |

These checks use `check` blocks (warnings, non-blocking) rather than `precondition` blocks (blocking). The workspace guardrail above is the only blocking validation.

**Hard validation locals** (`locals.tf`) — These fire as **blocking errors** at plan time using the `tobool()` coercion trick:

| Local | Condition | Error if violated |
| --- | --- | --- |
| `validate_standby_encryption_key` | `dr="standby"` requires primary encryption key available | Standby deployment requires primary encryption key via remote state or `existing_storage_encryption_key` variable |
| `validate_standby_storage_account_key` | `dr="standby"` requires primary storage account key available | Standby deployment requires primary storage account key via remote state or `azure_recover_from_accountkey` variable |

### 4.7 Remote State Data Flow

The secondary cluster reads the primary's Terraform state via `primary_remote_state_config` to obtain storage credentials, encryption keys, and Traffic Manager endpoint IDs. The primary reads the secondary's state via `secondary_remote_state_config` to include the secondary's AKS IPs in its storage firewall rules. For how the firewall merging works in detail, see [Section 4.2.4](#424-azure-storage-for-dr).

| Direction | Data Exchanged | Purpose |
| --- | --- | --- |
| Primary → Secondary | `storage_account_id` | Target for firewall update and live API read |
| Primary → Secondary | `storage_encryption_key` | Decrypt global snapshot |
| Primary → Secondary | `storage_account_key` | Authenticate to primary storage |
| Primary → Secondary | `storage_acct_name`, `storage_acct_container_name` | Locate primary bucket |
| Primary → Secondary | Live firewall rules (via `data "azapi_resource"`) | Current IP and VNet rules to merge with secondary's IPs |
| Primary → Secondary | `AZURE_STORAGE_OBJECT_KEY_PREFIX` | Snapshot path prefix to locate data in primary bucket |
| Primary → Secondary | `traffic_manager_primary_endpoint_id` | Failover function alert target (standby monitors this endpoint) |
| Secondary → Primary | `aks_effective_outbound_ips` (via remote state) | Merged into primary storage firewall `ipRules` |
| Secondary → Primary | `dr_storage_access_subnet_ids` (via remote state) | Merged into primary storage firewall `virtualNetworkRules` |

**Verification (after secondary `terraform apply`):**

- Confirm secondary AKS outbound IPs appear in primary storage `ipRules`: `az storage account show --name <primary-sa> --resource-group <primary-rg> --query "networkRuleSet.ipRules" -o table`
- Confirm secondary subnets appear in primary storage `virtualNetworkRules`: `az storage account show --name <primary-sa> --resource-group <primary-rg> --query "networkRuleSet.virtualNetworkRules[].virtualNetworkResourceId" -o tsv`
- Confirm `Storage Blob Data Reader` RBAC assignment exists for the secondary's managed identity on the primary storage account


### 4.8 Module Deployment Matrix

| Module | Primary (`dr="active"`) | Secondary (`dr="standby"`) | Non-DR (`dr=""`) |
| --- | --- | --- | --- |
| `module.azure-core` | Yes | Yes | Yes |
| `module.azure-keyvault` | Yes | Yes | Yes |
| `module.azure-kubernetes` | Yes | Yes | Yes |
| `module.logscale-storage-account` | Yes | Yes | Yes |
| `module.pre-install` | Yes | Yes | Yes |
| `module.logscale` | Yes (operator replicas: 1) | Yes (operator replicas: 0) | Yes |
| `module.traffic-manager` | Yes (when `manage_traffic_manager=true`) | No | No |
| `module.dr-failover-function` | No | Yes (when `dr_failover_function_enabled=true`) | No |

**Notes:**

* **Backend/tfvars validation**: Each tfvars file includes `workspace_name` which is validated against expected values; a mismatch triggers an error to prevent applying the wrong configuration.
* **Inline provider credentials**: The kubernetes and helm providers read AKS credentials directly from `module.azure-kubernetes` outputs — no `az aks get-credentials` step is needed for Terraform operations.
* **DR module conditions**: `module.traffic-manager` only deploys when `dr="active"` AND `manage_traffic_manager=true`. `module.dr-failover-function` only deploys when `dr="standby"` AND `dr_failover_function_enabled=true`.

### 4.9 Module Dependency Graph

Follow this order to apply Terraform safely and avoid dependency issues.

Each module references outputs from upstream modules. The diagram below shows the dependency order -- modules must be deployed top-to-bottom. Deploying out of order will result in missing references or Terraform errors.

**Note:** `module.logscale-storage-account` depends on `module.azure-kubernetes` because the storage module references `k8s_cluster_principal_id` to grant the AKS managed identity read access to the primary storage account during DR standby. When both modules are included in the same targeted apply (`-target`), Terraform resolves this dependency automatically and creates `azure-kubernetes` first.

```mermaid
graph TD
    A[module.azure-core]:::infra --> B[module.azure-keyvault]:::infra
    B --> C[module.azure-kubernetes]:::infra
    B --> D[module.logscale-storage-account]:::storage
    C --> D
    C --> E[module.pre-install]:::prep
    D --> E
    E --> I[module.logscale.module.crds]:::app
    I --> F[module.logscale]:::app
    F --> G["module.traffic-manager<br/><i>primary only, if manage_traffic_manager=true</i>"]:::dr
    F --> H["module.dr-failover-function<br/><i>secondary only, if dr_failover_function_enabled=true</i>"]:::dr

    classDef infra fill:#dae8fc,stroke:#6c8ebf,color:#000
    classDef storage fill:#fff2cc,stroke:#d6ae22,color:#000
    classDef prep fill:#e1d5e7,stroke:#9673a6,color:#000
    classDef app fill:#d5e8d4,stroke:#82b366,color:#000
    classDef dr fill:#f8cecc,stroke:#b85450,color:#000
```

### 4.10 Primary Cluster Deployment

The primary cluster deploys all shared infrastructure modules plus the Traffic Manager module. Set `dr = "active"` in your tfvars.

**Minimal example `primary-<region>.tfvars` (DR-relevant settings only)**

```hcl
dr                          = "active"
azure_resource_group_region = "<primary-region>"
resource_name_prefix        = "primary"
azure_subscription_id       = "your-subscription-id"
# Traffic Manager (only on primary)
manage_traffic_manager        = true
global_logscale_hostname = "logscale-dr"
traffic_manager_dns_zone_name     = "example.com"
# Option A: DNS zone in Azure - module creates CNAME automatically
traffic_manager_dns_zone_resource_group = "dns-rg"
traffic_manager_create_dns_record = true
# Option B: DNS zone external (e.g., AWS Route 53) - create CNAME manually
# traffic_manager_dns_zone_resource_group = "" # Empty - no Azure DNS zone
# traffic_manager_create_dns_record = false # Skip Azure DNS CNAME creation
# Then manually create CNAME: logscale-dr.example.com -> logscale-dr.trafficmanager.net
```

| Step | Module | Purpose |
| --- | --- | --- |
| 1 | `module.azure-core` | VNet, subnets, NAT gateway, public IP |
| 2 | `module.azure-keyvault` | Key Vault for secrets |
| 3 | `module.azure-kubernetes` | AKS cluster and node pools |
| 4 | `module.logscale-storage-account` | Storage account and blob container |
| 5 | `module.pre-install` | Namespace, encryption key, and storage account key secrets |
| 6 | `module.logscale.module.crds` | CRDs (cert-manager, strimzi, humio-operator) |
| 7 | `module.logscale` | LogScale application stack (operators, HumioCluster) |
| 8 | `module.traffic-manager` | Traffic Manager profile and primary endpoint (only when `manage_traffic_manager = true`) |

**Commands**

```bash
# Select the primary workspace (terraform init already completed in Section 4.5)
terraform workspace select primary

# 1. Core networking (VNet, subnets, NAT gateway, public IP)
terraform apply -var-file=primary-<region>.tfvars \
  -target="module.azure-core"

# 2. Key Vault
terraform apply -var-file=primary-<region>.tfvars \
  -target="module.azure-keyvault"

# 3. AKS cluster and node pools
terraform apply -var-file=primary-<region>.tfvars \
  -target="module.azure-kubernetes"

# 4. Storage account and container (depends on AKS for DR RBAC)
terraform apply -var-file=primary-<region>.tfvars \
  -target="module.logscale-storage-account"

# 5. Pre-install module (namespace + encryption key secret)
terraform apply -var-file=primary-<region>.tfvars \
  -target="module.pre-install"

# 6. CRDs (cert-manager, strimzi, humio-operator CRDs must exist before LogScale resources)
terraform apply -var-file=primary-<region>.tfvars \
  -target="module.logscale.module.crds"

# 7. LogScale application stack
terraform apply -var-file=primary-<region>.tfvars \
  -target="module.logscale"

# 8. Traffic Manager (primary only)
terraform apply -var-file=primary-<region>.tfvars \
  -target="module.traffic-manager"

# Final: full apply to ensure all resources are in sync
terraform apply -var-file=primary-<region>.tfvars
```

**Verify**

```bash
az aks show --resource-group <resource-group-name> --name <aks-cluster-name>
terraform output
# shows storage_acct_name, storage_acct_container_name, and a sensitive storage_encryption_key
```

### 4.11 Secondary Cluster Deployment

The secondary cluster deploys the same shared infrastructure modules plus the DR failover function. Set `dr = "standby"` in your tfvars. The standby cluster reads the primary's remote state to obtain storage credentials, encryption keys, and Traffic Manager endpoint IDs.

**Minimal example `secondary-<region>.tfvars` (DR-relevant settings only)**

```hcl
dr = "standby"
azure_resource_group_region = "<secondary-region>"
resource_name_prefix = "secondary"
azure_subscription_id = "your-subscription-id"
# DR routing: false = digest pod serves all traffic (Phase 1 failover)
#             true  = dedicated UI/ingest pods handle traffic (Phase 2 failover)
dr_use_dedicated_routing = false
# Remote state to fetch primary outputs (uses workspace to access primary state)
primary_remote_state_config = {
  backend   = "azurerm"
  workspace = "primary" # Read from primary workspace state
  config = {
    # These values must match your backend-configs/production-primary.hcl file
    resource_group_name  = "terraform-state-rg"
    storage_account_name = "<your_storage_account_name>"
    container_name       = "tfstate"
    key                  = "logscale-azure-primary.tfstate"
  }
}
# Traffic Manager DNS zone name - REQUIRED for ingress to accept traffic for the global DR FQDN
# This must match the primary's traffic_manager_dns_zone_name value
traffic_manager_dns_zone_name = "example.com"
# Global hostname - REQUIRED alongside traffic_manager_dns_zone_name for ingress_extra_hostnames
# This must match the primary's global_logscale_hostname value
global_logscale_hostname = "logscale-dr"
# DR failover function - deploys Azure Function to monitor primary and trigger failover
dr_failover_function_enabled = true
# Recovery hints (fallback if remote state is unavailable)
azure_recover_from_replace_region = "<primary-region>/<secondary-region>"
```

**Important:** The `traffic_manager_dns_zone_name` variable must be set on the standby cluster even though `manage_traffic_manager = false`. This enables the `ingress_extra_hostnames` configuration which adds the global DR FQDN to the ingress, allowing Traffic Manager health checks and user traffic to reach the secondary cluster via the global hostname.

**Standby Cluster Initial State:**

When `dr = "standby"`, the secondary cluster is provisioned with a minimal infrastructure footprint, but LogScale stays offline until the operator is scaled up. System, Digest, Kafka, and Ingress node pools are created; UI and Ingest are **not created** to save costs. See [Section 4.2.5](#425-aks-node-pool-topology) for the full node pool matrix and creation logic.

**Running Pods (initial state):**

* **Kafka brokers**: 3-5 replicas (per `kafka_broker_pod_replica_count` in cluster size) - Required for LogScale to function when scaled up
* **Cert-manager**: Running - Maintains certificates automatically
* **TopoLVM**: Running - LVM volume provisioner for Humio storage
* **Ingress controller**: Running to keep load balancer target group healthy
* **humio-operator-webhook**: Running (1 replica) - The webhook admission controller runs as a separate deployment from the operator and stays at 1 replica even on standby

**Not Running:**

* **Humio operator**: 0 replicas (enforced on every `terraform apply` when `dr="standby"`) until failover/promotion.
* **LogScale pods**: 0 replicas (operator is off; HumioCluster declares nodeCount=1).
* **LogScale ingest/UI pods**: 0 replicas - not part of standby topology; added when `dr` becomes `active`.

| Step | Module | Purpose |
| --- | --- | --- |
| 1 | `module.azure-core` | VNet, subnets, NAT gateway, public IP |
| 2 | `module.azure-keyvault` | Key Vault for secrets |
| 3 | `module.azure-kubernetes` | AKS cluster and node pools |
| 4 | `module.logscale-storage-account` | Storage account, blob container, and cross-region RBAC to primary storage |
| 5 | `module.pre-install` | Namespace, encryption key (from primary), and storage account key secrets |
| 6 | `module.logscale.module.crds` | CRDs (cert-manager, strimzi, humio-operator) |
| 7 | `module.logscale` | LogScale application stack (humio-operator scaled to 0 replicas in standby) |
| 8 | `module.dr-failover-function` | Azure Function + metric alert for automated failover (only when `dr_failover_function_enabled = true`) |

**Commands**

```bash
# Select the secondary workspace (terraform init already completed in Section 4.5)
terraform workspace select secondary

# 1. Core networking (VNet, subnets, NAT gateway, public IP)
terraform apply -var-file=secondary-<region>.tfvars \
  -target="module.azure-core"

# 2. Key Vault
terraform apply -var-file=secondary-<region>.tfvars \
  -target="module.azure-keyvault"

# 3. AKS cluster and node pools
terraform apply -var-file=secondary-<region>.tfvars \
  -target="module.azure-kubernetes"

# 4. Storage account and container (depends on AKS for DR RBAC)
terraform apply -var-file=secondary-<region>.tfvars \
  -target="module.logscale-storage-account"

# 5. Pre-install module (namespace + encryption key secret)
terraform apply -var-file=secondary-<region>.tfvars \
  -target="module.pre-install"

# 6. CRDs (cert-manager, strimzi, humio-operator CRDs must exist before LogScale resources)
terraform apply -var-file=secondary-<region>.tfvars \
  -target="module.logscale.module.crds"

# 7. LogScale application stack
terraform apply -var-file=secondary-<region>.tfvars \
  -target="module.logscale"

# 8. DR failover function (standby only)
terraform apply -var-file=secondary-<region>.tfvars \
  -target="module.dr-failover-function"

# Final: full apply to ensure all resources are in sync
terraform apply -var-file=secondary-<region>.tfvars
```

**Verify**

```bash
az aks show --resource-group <resource-group-name> --name <aks-cluster-name>
# Encryption keys match (compare hashes)
kubectl get secret -n logging logscale-storage-encryption-key --context aks-primary -o jsonpath='{.data.azure-storage-encryption-key}' | base64 -d | shasum -a 256
kubectl get secret -n logging logscale-storage-encryption-key --context aks-secondary -o jsonpath='{.data.azure-storage-encryption-key}' | base64 -d | shasum -a 256
# Verify storage credentials secret exists
kubectl get secret logscale-storage-encryption-key -n logging --context aks-secondary
# Pods minimal on secondary
kubectl get pods -n logging --context aks-secondary
```

## 5. DR Failover

### 5.1 Stage 1: DR Provisioning and Standby Readiness

**Stage 1: DR Provisioning Architecture**

![Stage 1: DR Provisioning Architecture](docs/images/stage1_azure.png)

All variables listed in this section are set automatically by Terraform — no manual configuration is required.

#### 5.1.1 Azure DR Recovery Environment Variables

The following `AZURE_RECOVER_FROM_*` environment variables are deployed **only on the secondary (standby) cluster**. They are automatically set by Terraform (in `locals.tf`) when `dr = "standby"` — no manual configuration is required. Their values are derived from the primary cluster's remote state or fallback tfvars variables.

These variables tell the standby LogScale instance where to find the primary cluster's storage bucket and how to authenticate to it. When the standby cluster is activated during failover (humio-operator scaled to 1), LogScale reads these variables at startup and performs the following recovery sequence:

1. **Snapshot discovery** — LogScale searches for the newest global snapshot in the primary's Azure Blob container using `AZURE_RECOVER_FROM_BUCKET`, `AZURE_RECOVER_FROM_ACCOUNTNAME`, `AZURE_RECOVER_FROM_ACCOUNTKEY`, and `AZURE_RECOVER_FROM_ENDPOINT_BASE` to authenticate and locate the data.
2. **Snapshot download** — The global snapshot is downloaded from the primary bucket at the path specified by `AZURE_RECOVER_FROM_OBJECT_KEY_PREFIX` (e.g., `z072ef-drpri/globalsnapshots/`), and decrypted using `AZURE_RECOVER_FROM_ENCRYPTION_KEY`.
3. **Snapshot patching** — LogScale patches the recovered snapshot to adapt it for the secondary cluster:
   - Replaces region strings in bucket configurations using `AZURE_RECOVER_FROM_REPLACE_REGION` (e.g., `centralus` → `eastus2`)
   - Marks the primary bucket as **read-only** (the secondary reads existing segments from primary but writes new segments to its own bucket)
   - Resets host assignments and cluster partition state so the secondary can reassign them
4. **Bootstrap** — The patched snapshot initializes LogScale's data layer on the secondary cluster, effectively restoring the primary's metadata (repos, users, dashboards, ingest tokens, etc.) while redirecting new writes to the secondary's own storage account.


| Env Var | Purpose |
| --- | --- |
| `AZURE_RECOVER_FROM_BUCKET` | The Azure Blob container name to recover from |
| `AZURE_RECOVER_FROM_ACCOUNTNAME` | Storage account name |
| `AZURE_RECOVER_FROM_ACCOUNTKEY` | Storage account access key |
| `AZURE_RECOVER_FROM_ENDPOINT_BASE` | Blob endpoint URL |
| `AZURE_RECOVER_FROM_OBJECT_KEY_PREFIX` | Object key prefix in primary bucket (e.g., `z072ef-drpri`) |
| `AZURE_RECOVER_FROM_ENCRYPTION_KEY` | Encryption key matching primary's `AZURE_STORAGE_ENCRYPTION_KEY` |
| `AZURE_RECOVER_FROM_REPLACE_REGION` | Region replacement mapping (format: `old/new`) |

#### Common DR Environment Variables (Non-Provider-Specific)

| Env Var | Purpose | Default |
| --- | --- | --- |
| `BUCKET_STORAGE_MULTIPLE_ENDPOINTS` | **Required for DR.** Allows each bucket to keep its own storage endpoint. | `false` |
| `ENABLE_ALERTS` | Controls alert firing. Set automatically: `true` for `dr="active"`, `false` for `dr="standby"`. When `dr=""` (non-DR deployment), this env var is **omitted entirely** from the HumioCluster spec (LogScale default behavior applies). | (varies) |

#### Why `BUCKET_STORAGE_MULTIPLE_ENDPOINTS=true` is Required for Azure DR

In Azure, each storage account has a unique endpoint URL (e.g., `primaryacct.blob.core.windows.net` vs `secondaryacct.blob.core.windows.net`). This differs from AWS S3 or GCS where buckets in the same region share a common endpoint.

**The problem without this setting:**

* By default, LogScale assumes all buckets use the same endpoint
* When the standby cluster starts, it overwrites ALL bucket endpoints with its own endpoint
* This means the primary bucket's data becomes inaccessible because LogScale tries to reach `primaryacct` data through the `secondaryacct` endpoint
* Result: 403 authentication errors during DR recovery

**What this setting does:**

* Tells LogScale to treat each bucket's endpoint configuration independently
* The primary bucket keeps pointing to `primaryacct.blob.core.windows.net`
* The secondary bucket keeps pointing to `secondaryacct.blob.core.windows.net`
* Result: DR recovery works because each bucket is accessed via its correct endpoint

**How it's configured:**

* Terraform automatically sets this when `dr` is not empty (see `locals.tf`)
* Both primary (`dr="active"`) and standby (`dr="standby"`) clusters get this setting
* No manual configuration required

**Verification:**

```bash
# Check the env var is set on the HumioCluster
kubectl get humiocluster -n logging -o jsonpath='{.items[0].spec.environmentVariables}' | \
jq '.[] | select(.name=="BUCKET_STORAGE_MULTIPLE_ENDPOINTS")'
# Expected: {"name":"BUCKET_STORAGE_MULTIPLE_ENDPOINTS","value":"true"}
```

**Why `AZURE_RECOVER_FROM_REPLACE_BUCKET` is NOT set:** Azure storage accounts have unique endpoints (e.g., `primaryacct.blob.core.windows.net`), unlike S3/OCI which share regional endpoints. Setting `REPLACE_BUCKET` would swap container names but keep the secondary's endpoint, causing 403 authentication errors. Instead, the `AZURE_RECOVER_FROM_ENDPOINT_BASE` and `AZURE_RECOVER_FROM_ACCOUNTNAME` variables point directly to the primary storage account. During recovery, the bucket entity from the primary snapshot is marked `readOnly=true`, which prevents LogScale from uploading new segments to it (see `BucketStorageUploadJob.scala:286-289`). New segments are written only to the secondary's own bucket.

**Environment Variable Naming Convention:**

```none
{provider.envVarPrefix}_{purpose}_{configKey}
```

For Azure DR recovery: `AZURE` + `_RECOVER_FROM_` + `{configKey}`

---

The steps described in the sections below are performed when a disaster scenario occurs, such as when a node pool becomes unavailable or the entire Azure region becomes inaccessible. Execute these steps when the primary cluster is unreachable and you need to activate the secondary cluster to restore service.

### 5.2 Stage 2: Failover - Scale up Humio and read global snapshot

**Stage 2: Failover Architecture**

![Stage 2: Failover Architecture](docs/images/stage2_azure.png)

#### 5.2.1 Secondary Readiness Required Steps

Run on secondary to ensure it's ready to promote later.

On standby, the HumioCluster already declares `nodeCount=1`, but the Humio operator is scaled to 0. When the Humio operator is scaled to 1 (by the Azure Function on health check failure or manually), it reconciles the HumioCluster and starts a single LogScale pod. That pod detects the `AZURE_RECOVER_FROM_*` environment variables, fetches the global snapshot from the primary Azure Blob container, patches bucket/region references to the secondary, marks the primary container read-only, clears host/partition assignments, and writes the patched snapshot to the secondary container.

1) Scale the Humio operator on secondary

* With Azure Function enabled (default): Traffic Manager health check failure → Azure Monitor Alert → Azure Function scales `humio-operator` replicas to 1. No further action needed.
* Manually (e.g., for tests or if Azure Function is disabled):

```bash
kubectl --context aks-secondary -n logging scale deploy humio-operator --replicas=1
```

Do **not** patch `spec.nodeCount`; it is already set to 1. The operator must be running for the Humio pod to start.

**What Happens After Operator Starts:**

1. The Humio operator reconciles and creates the Humio pod.
2. The pod reads `AZURE_RECOVER_FROM_*` env vars.
3. It lists and downloads the latest `global-snapshot.json` from the **primary container**.
4. It patches the snapshot to reference the secondary container/region and credentials.
5. It loads the patched snapshot into memory.
6. The cluster starts up with the recovered metadata state; data segments remain in the primary container (read-only access).

2) Spot-check pods on secondary

```bash
kubectl --context aks-secondary -n logging get pods
# Expect humio-operator (1/1), one Humio pod once recovery starts, and Kafka components running
```

#### 5.2.2 DNS Architecture and Traffic Flow

This section explains how users access LogScale from a DNS perspective and how traffic flows through the system during normal operations and failover scenarios.

#### Public Access URLs

Both access methods are **public** and reach the LogScale cluster via the internet:

| URL Type | Example | Purpose |
| --- | --- | --- |
| Cluster-specific | `<prefix>.<region>.cloudapp.azure.com` | Direct access to a specific cluster |
| Global DR | `<global_hostname>.<dns_zone>` | Failover-aware access via Traffic Manager |

#### DNS Resolution Chain

**Cluster-specific URL** (direct access — always resolves to the same cluster):

```mermaid
flowchart LR
    CLIENT["User/Client"] -->|"DNS lookup"| AZURE["Azure DNS<br/>(cloudapp.azure.com)"]
    AZURE -->|"A record"| IP["Cluster LB<br/>Public IP"]

    style CLIENT fill:#fff3e6,stroke:#cc6600
    style AZURE fill:#e6f3ff,stroke:#0066cc
    style IP fill:#d4edda,stroke:#28a745
```

**Global DR URL** (failover-aware — resolves to the healthy cluster):

```mermaid
flowchart LR
    CLIENT["User/Client"] -->|"1. DNS lookup"| DNS["DNS Provider<br/>&lt;global_hostname&gt;.&lt;dns_zone&gt;"]
    DNS -->|"2. CNAME"| TM["Traffic Manager<br/>&lt;global_hostname&gt;.trafficmanager.net"]
    TM -->|"3. Priority routing"| IP["Healthy Cluster<br/>Public IP"]

    style CLIENT fill:#fff3e6,stroke:#cc6600
    style DNS fill:#e1d5e7,stroke:#9673a6
    style TM fill:#e6f3ff,stroke:#0066cc
    style IP fill:#d4edda,stroke:#28a745
```

#### Traffic Flow Diagram

**Normal Operation (Primary Healthy):**

```mermaid
flowchart LR
    CLIENT["User/Client"] -->|"1. DNS lookup"| DNS["DNS Provider"]
    DNS -->|"2. CNAME"| TM["Traffic Manager"]

    TM -->|"3. Priority 1<br/>healthy"| P_IP["Primary<br/>Public IP"]
    TM -.->|"Priority 2<br/>standby"| S_IP["Secondary<br/>Public IP"]

    P_IP -->|"4. HTTPS"| P_ING["Ingress<br/>Controller"]
    P_ING -->|"5. Route"| P_POD["LogScale<br/>Pods"]

    style CLIENT fill:#fff3e6,stroke:#cc6600
    style DNS fill:#e1d5e7,stroke:#9673a6
    style TM fill:#e6f3ff,stroke:#0066cc
    style P_IP fill:#d4edda,stroke:#28a745
    style P_ING fill:#d4edda,stroke:#28a745
    style P_POD fill:#d4edda,stroke:#28a745
    style S_IP fill:#f0f0f0,stroke:#999,stroke-dasharray: 5 5
```

**During Failover (Primary Unhealthy):**

```mermaid
flowchart LR
    CLIENT["User/Client"] -->|"1. DNS lookup"| DNS["DNS Provider"]
    DNS -->|"2. CNAME"| TM["Traffic Manager"]

    TM -.->|"Priority 1<br/>unhealthy"| P_IP["Primary<br/>Public IP"]
    TM -->|"3. Priority 2<br/>now active"| S_IP["Secondary<br/>Public IP"]

    S_IP -->|"4. HTTPS"| S_ING["Ingress<br/>Controller"]
    S_ING -->|"5. Route"| S_POD["LogScale<br/>Pods"]

    style CLIENT fill:#fff3e6,stroke:#cc6600
    style DNS fill:#e1d5e7,stroke:#9673a6
    style TM fill:#e6f3ff,stroke:#0066cc
    style P_IP fill:#f8d7da,stroke:#dc3545,stroke-dasharray: 5 5
    style S_IP fill:#d4edda,stroke:#28a745
    style S_ING fill:#d4edda,stroke:#28a745
    style S_POD fill:#d4edda,stroke:#28a745
```

#### Why Two URL Types?

| Aspect | Cluster-specific URL | Global DR URL |
| --- | --- | --- |
| **Failover** | No automatic failover | Automatic via Traffic Manager |
| **Use case** | Direct cluster management, debugging | Production client access |
| **DNS TTL** | Standard Azure DNS | Low TTL (60s) for fast failover |
| **Health checks** | None | Traffic Manager probes `/api/v1/status` |

#### Client Configuration Recommendation

**For production clients (log shippers, applications):**

* Use the global DR URL: `https://<global_hostname>.<dns_zone>`
* Automatic failover with no client reconfiguration needed

**For cluster administration:**

* Use cluster-specific URLs for direct access
* Primary: `https://<primary-prefix>.<region>.cloudapp.azure.com`
* Secondary: `https://<secondary-prefix>.<region>.cloudapp.azure.com`

#### Verification Commands

```bash
# Trace DNS resolution for global DR URL
dig +trace <global_hostname>.<dns_zone>
# Check Traffic Manager routing
dig <global_hostname>.trafficmanager.net
# Verify which cluster is currently serving traffic
curl -s "https://<global_hostname>.<dns_zone>/api/v1/status" | jq '.version'
# Compare with direct cluster access
curl -s "https://<prefix>.<region>.cloudapp.azure.com/api/v1/status" | jq '.version'
```

#### 5.2.3 Traffic Routing During Failover

During failover, all traffic is directed to the single LogScale digest pod via Kubernetes label selectors. Understanding these labels is critical for troubleshooting traffic routing issues.

**Label Selectors Used:**

| Label | Value | Purpose |
| --- | --- | --- |
| `app.kubernetes.io/name` | `humio` | Generic label matching ANY LogScale pod |
| `humio.com/node-pool` | `<cluster-name>` | Pool-specific label for digest pods |

#### 5.2.4 Verify DR Recovery Succeeded (logs and snapshot)

**LogScale Azure DR Architecture**

![LogScale Azure DR Architecture](docs/images/Logscale_Azure_DR_Failover.png)

Log in to the secondary LogScale cluster UI, open the Humio repository, and run the following query:

**Query**

```none
DataSnapshotLoader
| #kind != threaddumps
```

You should see messages similar to:

```none
Checking bucket storage localAndHttpWereEmpty=true
Trying to fetch a global snapshot from bucket storage azure if one exists in bucket=secondarylogscalecontainer
Fetching global snapshot from bucket storage azure found no snapshot to fetch.
Trying to fetch a global snapshot as recovery source from bucket storage in azure
Trying to fetch a global snapshot from bucket storage azure if one exists in bucket=primarylogscalecontainer
Fetched global snapshot from bucket storage azure found snapshot with epochOffset={epoch=0 offset=1329609}
Fetched a global snapshot as recovery source from bucket storage in azure and got snapshot with epochOffset={epoch=0 offset=1329609} now patching...
Snapshots to choose from, last is better...; List({epoch=0 offset=1329609},azure)) using kafkaMinOffsetOpt of Some(KafkaMinOffset(...))
Selecting snapshot from source=azure with epochOffset={epoch=0 offset=1329609}
updateSnapshotForDisasterRecovery: Patching region using from=eastus to=westus on bucketId=1
updateSnapshotForDisasterRecovery: Patching bucket using from=primarylogscalecontainer to=secondarylogscalecontainer on bucketId=1
updateSnapshotForDisasterRecovery: Patching access configs from RECOVER_FROM on bucketId=1
updateSnapshotForDisasterRecovery: setting readOnly=true on bucketId=1 keyPrefix= new value for bucket=secondarylogscalecontainer
```

**Inspect the snapshot file on a secondary pod**

```bash
kubectl config use-context aks-secondary
POD=$(kubectl -n logging get pod -l app.kubernetes.io/name=humio -o jsonpath='{.items[0].metadata.name}')
kubectl -n logging exec "$POD" -c humio -- cat /data/humio-data/global-data-snapshot.json | head -60
# Confirm bucket/region reflect the secondary and readOnly flags are correct
```

**Ready to promote when**

* Operator is 1/1 on secondary.
* Kafka components exist on secondary after re-apply.
* DataSnapshotLoader logs match the expected sequence above.
* Snapshot file shows patched region/bucket pointing to secondary; encryption keys match.

### 5.3 Stage 3: Promote Secondary to Active

**Stage 3: Promotion Architecture**

![Stage 3: Promotion Architecture](docs/images/stage3_azure.png)

Once the LogScale pod is running and has successfully read the global snapshot from the primary Azure Blob container, the cluster can be promoted to active status.

#### 5.3.1 Zero-Downtime Promotion (Two-Phase Apply)

This procedure promotes the secondary cluster to active with **zero downtime** by keeping the single digest pod serving all traffic while dedicated UI/Ingest node pools scale up.

**Phase 1 — Promote with shared routing:**

```bash
# Edit tfvars: set active mode but keep shared routing
vi secondary-<region>.tfvars
dr = "active"
dr_use_dedicated_routing = false   # digest pod serves UI + ingest traffic

terraform workspace select secondary
terraform apply -var-file=secondary-<region>.tfvars
```

Phase 1 creates the UI and Ingest node pools and scales the operator, but all ingress traffic continues routing to the existing digest pod via the shared `app.kubernetes.io/name=humio` selector. There are **no 503s** during this phase.

**Phase 2 — Switch to dedicated routing:**

Once the UI and Ingest pods are Running and Ready:

```bash
# Edit tfvars: enable dedicated pool routing
vi secondary-<region>.tfvars
dr_use_dedicated_routing = true    # route to dedicated UI/Ingest pods

terraform apply -var-file=secondary-<region>.tfvars
```

Phase 2 updates the ingress services to use pool-specific selectors (`humio-ui`, `humio-ingest`), directing traffic to the dedicated pods. The transition is seamless because the new pods are already healthy.


**What changes automatically:**

* **Creates UI and Ingest node pools** (if `logscale_cluster_type` requires them) - these are not present in standby mode.
* Scales node groups to production sizes.
* Sets production replication factor and enables auto-rebalance.
* Enables alerts by setting `ENABLE_ALERTS=true`.
* Humio operator scales to 1 and HumioCluster `nodeCount` follows production values.
* Azure Function resources are destroyed (no longer needed on active cluster). **Before promoting**, run `terraform state rm 'module.dr-failover-function[0].azapi_resource.traffic_manager_secondary_endpoint'` to preserve the secondary Traffic Manager endpoint in Azure (see [Section 5.3.2](#532-traffic-manager-behavior-during-dr)).

#### 5.3.2 Traffic Manager Behavior During DR

#### Endpoint Architecture

Traffic Manager uses **Priority** routing with two external endpoints:

* **Primary endpoint** (priority 1) — created by `module "traffic-manager"` in the **primary** Terraform state (`manage_traffic_manager = true && dr = "active"`)
* **Secondary endpoint** (priority 2) — created by `azapi_resource.traffic_manager_secondary_endpoint` in `module "dr-failover-function"` in the **secondary** Terraform state (`dr = "standby"`)

The secondary cluster discovers the Traffic Manager profile from the primary's remote state — no manual wiring required.

**Key point:** The TM profile and primary endpoint live in the **primary** Terraform state. During a failover, nobody runs `terraform apply` on the primary state, so the TM profile and both endpoints persist in Azure unchanged. Traffic Manager health probes independently detect the primary is down and route traffic to the secondary (priority 2).

> **Known gap:** The secondary TM endpoint is currently inside `module "dr-failover-function"`, which has `count = var.dr == "standby"`. When you promote the secondary (`dr = "active"`), `terraform apply` will attempt to destroy this endpoint along with the Azure Function resources. To prevent this, `terraform state rm` the endpoint before promoting, or move the endpoint resource outside the `dr-failover-function` module in a future refactor.

#### Automatic Failback Prevention

**Design goal:** After failover, traffic must never automatically return to the primary. A recovering primary may pass health probes but have inconsistent data or missing ingest.

Three independent layers prevent automatic failback:

1. **Azure Function disables the primary endpoint** — during failover, `disable_primary_tm_endpoint()` sets `endpointStatus = Disabled` via the Azure Management API. Even if the primary recovers, Traffic Manager will not route to a disabled endpoint. Requires `Traffic Manager Contributor` role (`azurerm_role_assignment.function_tm_contributor`).
2. **No `terraform apply` on primary during DR** — the primary endpoint is defined with `enabled = true` in Terraform. Running `terraform apply` on the primary workspace would re-enable it, but this never happens during a failover event.
3. **Alert resolution does not re-enable the endpoint** — when the primary recovers and the alert resolves, the function only clears the holdoff tracking (`degraded-since` annotation). The endpoint stays `Disabled` until a human re-enables it.

The endpoint disable is **non-fatal** — if it fails, operator scaling still completes. However, this leaves a window where Traffic Manager could route back to a recovering primary.

#### Post-Failover Verification

> **CRITICAL:** Verify the primary endpoint is disabled immediately after any failover.

```bash
# Primary should show endpointStatus=Disabled
az network traffic-manager endpoint show \
  --resource-group <tm-resource-group> \
  --profile-name <tm-profile-name> \
  --name <primary-endpoint-name> \
  --type externalEndpoints \
  --query '{name: name, status: endpointStatus, monitor: endpointMonitorStatus}' -o table

# If endpointStatus is still "Enabled", disable it manually:
az network traffic-manager endpoint update \
  --resource-group <tm-resource-group> \
  --profile-name <tm-profile-name> \
  --name <primary-endpoint-name> \
  --type externalEndpoints \
  --endpoint-status Disabled

# Secondary should show endpointStatus=Enabled, endpointMonitorStatus=Online
az network traffic-manager endpoint show \
  --resource-group <tm-resource-group> \
  --profile-name <tm-profile-name> \
  --name <secondary-endpoint-name> \
  --type externalEndpoints \
  --query '{name: name, status: endpointStatus, monitor: endpointMonitorStatus}' -o table

# DNS should resolve to secondary IP
nslookup <global_logscale_hostname>.trafficmanager.net
```

If the disable failed, check Application Insights for the cause:

```kql
traces
| where message has "disable" and message has "TM endpoint"
| project timestamp, message, severityLevel
| order by timestamp desc
| take 5
```

#### Manual Failback Procedure

Failback is **never automatic**. After confirming the primary is fully healthy and data-consistent:

1. **Re-enable the primary endpoint:**
   ```bash
   az network traffic-manager endpoint update \
     --resource-group <tm-resource-group> \
     --profile-name <tm-profile-name> \
     --name <primary-endpoint-name> \
     --type externalEndpoints \
     --endpoint-status Enabled
   ```
2. **Monitor traffic shift:** Wait for the primary endpoint's `endpointMonitorStatus` to transition to `Online`. Traffic Manager then routes to priority 1.
3. **Scale down secondary LogScale and operator:**
   ```bash
   kubectl --context <secondary-context> -n <namespace> scale deploy humio-operator --replicas=0
   kubectl --context <secondary-context> -n <namespace> delete pods -l app.kubernetes.io/name=humio --force
   ```
4. **Reset secondary Kafka (rebuild PVCs):**

   While the secondary ran during failover, LogScale wrote global snapshots to the secondary's blob storage referencing the secondary Kafka's `global-events` topic offsets. On the next failover, these stale snapshots cause `OffsetOutOfRangeException` because Kafka is rebuilt with fresh offsets starting at 0.

   Delete the Strimzi Kafka pods and PVCs to force a clean rebuild:
   ```bash
   # Stop the Strimzi operator
   kubectl --context <secondary-context> -n <namespace> scale deploy strimzi-cluster-operator --replicas=0

   # Delete Kafka pods
   kubectl --context <secondary-context> -n <namespace> delete pods -l strimzi.io/kind=Kafka --force

   # Delete Kafka PVCs (this resets offsets to 0)
   kubectl --context <secondary-context> -n <namespace> delete pvc -l strimzi.io/kind=Kafka

   # Delete the StrimziPodSet to clear Strimzi's cached state
   kubectl --context <secondary-context> -n <namespace> delete strimzipodset -l strimzi.io/kind=Kafka

   # Restart Strimzi to recreate Kafka with fresh PVCs
   kubectl --context <secondary-context> -n <namespace> scale deploy strimzi-cluster-operator --replicas=1

   # Wait for Kafka pods to become ready
   kubectl --context <secondary-context> -n <namespace> wait pod -l strimzi.io/kind=Kafka --for=condition=Ready --timeout=180s
   ```

5. **Delete secondary global snapshots:**

   The secondary's blob storage contains global snapshots written during failover. These reference high Kafka offsets from the secondary's previous run. If left in place, the next failover will load a stale snapshot and crash with `OffsetOutOfRangeException` because the rebuilt Kafka starts at offset 0. Data segments are **not** deleted — only global snapshots need removal.

   > **Note:** Storage accounts use private endpoints — blobs can only be deleted from within the VNET. Use a pod on the secondary cluster or the simulation script's `failback` scenario, which handles this automatically.

   ```bash
   # From a pod in the secondary cluster (storage has private endpoints):
   # Only delete globalsnapshots/ prefix — preserves data segments
   kubectl --context <secondary-context> -n <namespace> run blob-cleanup --rm -it --restart=Never \
     --image=python:3.11-slim -- bash -c '
       pip install azure-storage-blob -q
       python3 -c "
   import os
   from azure.storage.blob import BlobServiceClient
   bsc = BlobServiceClient(
       account_url=\"https://<secondary-storage-account>.blob.core.windows.net\",
       credential=\"<secondary-storage-key>\")
   cc = bsc.get_container_client(\"<secondary-container>\")
   prefix = \"<secondary-blob-prefix>globalsnapshots\"
   blobs = [b for b in cc.list_blobs(name_starts_with=prefix) if b.size and b.size > 0]
   for b in blobs:
       cc.delete_blob(b.name)
   print(f\"Deleted {len(blobs)} global snapshot blobs\")
   "'
   ```

   Alternatively, use the simulation script which automates this:
   ```bash
   ./test/simulate-azure-dr-failover.sh failback
   ```

6. **Reset secondary to standby:**
   ```bash
   terraform workspace select secondary
   terraform apply -var-file=secondary-<region>.tfvars  # with dr="standby"
   ```
   This recreates the Azure Function module and scales the humio-operator back to 0 replicas.

> **Why steps 4-5 are required:** During failover, secondary LogScale writes global snapshots to its own blob storage. These snapshots reference the secondary Kafka's `global-events` topic offsets (e.g., offset 26000). During failback, Kafka PVCs are rebuilt (step 4) so offsets restart at 0. Without deleting the stale blob snapshots (step 5), the next failover loads a snapshot referencing offset 26000, but Kafka only has offset 0 — LogScale throws `OffsetOutOfRangeException` and crash-loops. This does not occur on the first failover because the secondary has never run before and its blob storage is empty.

> **Warning:** Do not run `terraform apply` on the primary state during an active failover — this would re-enable the endpoint and bypass failback prevention. It is safe to run after failback when the primary is already serving traffic.

#### 5.3.3 AZURE_RECOVER_FROM_* Environment Variable Preservation

**Current behavior:** The `AZURE_RECOVER_FROM_*` environment variables are set only when `dr="standby"` and are removed when promoting to `dr="active"` (or `dr=""`). This follows the Terraform locals logic (`local.dr_recovery_envvars` is conditional on `var.dr == "standby"`).

**Operational implication:** Removing these env vars changes the HumioCluster spec and may cause the operator to roll/recreate pods during promotion. Plan for a restart window as part of the promotion process.

**Verify promotion**

```bash
kubectl get humiocluster -n logging --context aks-secondary -o jsonpath='{.spec.environmentVariables}' | jq '.[] | select(.name | startswith("AZURE_RECOVER"))'
kubectl get humiocluster -n logging --context aks-secondary -o jsonpath='{.spec.nodeCount}'
# => production value
kubectl get pods -n logging --context aks-secondary
# => all pods running
```

### 5.4 Failover Timing Summary

#### 5.4.1 Overview

This section documents the expected time from primary failure detection to secondary cluster activation.

> **Note:** The timing measurements in this section were taken during testing with an **xsmall** cluster size and an **advanced** cluster type, without any real applications running on the AKS cluster. Production timings may vary depending on cluster size, workload, and resource contention.

#### 5.4.2 Failover Timing Breakdown

The failover process has multiple phases, each with configurable timing:

| Phase | Duration | Description |
| --- | --- | --- |
| **1. Alert Detection** | ~30-90s | Azure Monitor detects Traffic Manager probe failures (depends on probe interval) |
| **2. Alert Evaluation** | ~1-5 min | Azure Monitor alert rule evaluation period (typically 1-5 minutes) |
| **3. Pre-Failover Holdoff** | Configurable | `PRE_FAILOVER_FAILURE_SECONDS` - Function waits to prevent flapping |
| **4. Cooldown Check** | 0s | If a failover happened within `COOLDOWN_SECONDS`, abort |
| **5. Function Execution** | ~10-20s | Authentication + K8s API calls to scale operator |
| **6. Endpoint Disable** | ~2-5s | Disables primary TM endpoint to prevent automatic failback |

#### 5.4.3 Configuration Variables

| Variable | Default | Testing | Description |
| --- | --- | --- | --- |
| `dr_failover_function_pre_failover_failure_seconds` | 180 | 0 | Seconds to wait after alert before triggering failover |
| `dr_failover_function_cooldown_seconds` | 300 | 60 | Minimum seconds between failovers |
| `dr_failover_function_max_retries` | 3 | 3 | Maximum retry attempts for K8s API calls |
| `traffic_manager_health_check_interval` | 30 | 10 | Seconds between health probes (min: 10) |
| `traffic_manager_health_check_timeout` | 10 | 5 | Probe timeout in seconds (min: 5) |
| `traffic_manager_tolerated_failures` | 3 | 0 | Failures before unhealthy (0 = immediate) |

#### 5.4.4 How the Holdoff Works

1. **Alert fires** → HTTP trigger invokes the Azure Function
2. **Function records first-failure timestamp** as an annotation on the `humio-operator` Deployment (`logscale.dr/degraded-since-epoch`)
3. **Function checks holdoff**: `now - degraded_since >= PRE_FAILOVER_FAILURE_SECONDS`
4. **If NOT enough time has passed** → Function returns HTTP 202 and takes no action
5. **If enough time has passed** → Function patches `humio-operator` replicas 0→1, records `logscale.dr/last-failover-epoch`, and disables the primary TM endpoint

**Note:** The function is only invoked when the Azure Monitor alert fires. There is no timer-based retry mechanism.

#### 5.4.5 Total Expected Time (Detection → Function Complete)

| Configuration | Pre-Failover Wait | Total Time |
| --- | --- | --- |
| **Production** | 180s (3 min) | ~4-5 minutes |
| **Testing** | 0s (immediate) | ~1-2 minutes |

#### 5.4.6 Post-Failover Timeline

After Azure Function completes, additional time is required for full service restoration:

| Stage | Duration |
| --- | --- |
| Operator creates HumioCluster resources | ~30-60 seconds |
| LogScale pods scheduled and started | ~60-120 seconds |
| LogScale initialization (Kafka connect, recovery) | ~60-180 seconds |
| Traffic Manager detects secondary healthy | ~30 seconds |
| **Total (Function Complete → Service Ready)** | **~4-7 minutes** |

#### 5.4.7 End-to-End Timeline Summary

| Configuration | Detection → Function | Function → Service | **Total** |
| --- | --- | --- | --- |
| **Production** (pre_failover=180s) | ~4-5 min | ~4-7 min | **~9-12 minutes** |
| **Testing** (pre_failover=0s) | ~1-2 min | ~4-7 min | **~5-9 minutes** |

#### 5.4.8 Configuring for Testing vs Production

**For faster testing (apply to both primary and secondary):**

Primary cluster (`primary-centralus.tfvars`):

```hcl
# Traffic Manager health check - faster detection
traffic_manager_health_check_interval = 10 # Probe every 10 seconds (min)
traffic_manager_health_check_timeout = 5 # 5 second timeout
traffic_manager_tolerated_failures = 0 # First failure = unhealthy
```

Secondary cluster (`secondary-eastus2.tfvars`):

```hcl
# Azure Function - immediate failover
dr_failover_function_pre_failover_failure_seconds = 0 # No holdoff delay
dr_failover_function_cooldown_seconds = 60 # 1 minute cooldown
```

**Testing timeline: ~1-2 minutes** (10s probe + 1min alert + immediate function)

**For production (prevent false positives):**

Primary cluster:

```hcl
traffic_manager_health_check_interval = 30 # Probe every 30 seconds
traffic_manager_health_check_timeout = 10 # 10 second timeout
traffic_manager_tolerated_failures = 3 # 3 failures before unhealthy
```

Secondary cluster:

```hcl
dr_failover_function_pre_failover_failure_seconds = 180 # 3 minute holdoff
dr_failover_function_cooldown_seconds = 300 # 5 minute cooldown
```

**Production timeline: ~5-7 minutes** (90s probe failures + 1min alert + 3min holdoff)

## 6. Additional Resources

**Internal CrowdStrike Documentation:**

* **LogScale Cluster Management - Storage Bucket**: [LogScale Library](https://library.humio.com/deployment/cluster-management-storage-bucket.html#cluster-management-storage-bucket-start-another-cluster)

**External Resources:**

* **Terraform Remote State**: [HashiCorp Documentation](https://developer.hashicorp.com/terraform/language/state/remote-state-data)
* **AKS Documentation**: [Microsoft Azure](https://docs.microsoft.com/en-us/azure/aks/)
* **Azure Traffic Manager**: [Microsoft Azure](https://docs.microsoft.com/en-us/azure/traffic-manager/)
* **Azure Functions Documentation**: [Microsoft Azure](https://docs.microsoft.com/en-us/azure/azure-functions/)