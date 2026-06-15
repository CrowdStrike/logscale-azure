# Azure DR Failover Simulation Script

Script for testing LogScale DR failover on Azure AKS.

## Quick Start

```bash
# Check current status
./test/simulate-azure-dr-failover.sh status

# Simulate primary failure (triggers automatic failover)
./test/simulate-azure-dr-failover.sh primary-down

# Restore everything back to normal
./test/simulate-azure-dr-failover.sh failback
```

## Prerequisites

- Azure CLI authenticated (`az login`)
- kubectl with access to both clusters
- jq, terraform, curl

## Scenarios

| Command | What it does |
|---------|--------------|
| `status` | Shows current state of both clusters |
| `primary-down` | Kills primary, triggers failover to secondary |
| `failback` | Restores primary, resets secondary to standby |
| `failover` | Triggers failover without touching primary pods |
| `transient-outage` | Tests that brief outages don't trigger failover |

## Common Usage

### Test a full DR cycle

```bash
# 1. Check everything is healthy
./test/simulate-azure-dr-failover.sh status

# 2. Simulate primary failure
./test/simulate-azure-dr-failover.sh primary-down

# 3. Wait for failover to complete (watch the output)
#    - Alert fires
#    - Function scales secondary operator
#    - Secondary loads snapshot from primary's bucket
#    - Secondary becomes healthy

# 4. Restore to normal
./test/simulate-azure-dr-failover.sh failback
```

### Specify kubectl contexts (faster startup)

```bash
./test/simulate-azure-dr-failover.sh status \
    --primary-context aks-z072ef-drpri \
    --secondary-context aks-zrk1sg-drsec
```

### Debug mode

```bash
./test/simulate-azure-dr-failover.sh status --debug
```

## What `primary-down` Does

1. Scales primary humio-operator to 0
2. Deletes primary LogScale pods
3. Waits for Traffic Manager to detect unhealthy
4. Azure Monitor alert fires → triggers Azure Function
5. Function scales secondary humio-operator 0→1
6. Secondary loads snapshot from primary's storage
7. Secondary becomes healthy

## What `failback` Does

1. Disables DR alert (prevents re-triggering during restore)
2. Restores primary cluster (operator, pods)
3. Waits for Traffic Manager to show primary endpoint as "Online"
4. **Clears fired alerts immediately** after Traffic Manager is Online
5. Resets secondary to standby:
   - Scales operator to 0
   - Deletes all Kafka PVCs (fixes offset mismatches)
   - Clears storage container
6. Re-enables DR alert and verifies stability

**Why clear alerts after Traffic Manager is Online?** The alert must be cleared as soon as the primary endpoint is healthy. If we wait until after secondary cleanup, the alert could re-trigger the Azure Function and cause an unwanted failover.

**Why delete Kafka PVCs?** The secondary loads a snapshot with Kafka offsets from the primary. If secondary's Kafka has stale data, LogScale crashes with `OffsetOutOfRangeException`. Deleting PVCs gives it a fresh start.

**Alert states explained:**
- `alertState`: User-controllable state (New, Acknowledged, Closed) - script closes this via API
- `monitorCondition`: Azure Monitor state (Fired, Resolved) - changes when metric becomes healthy

The script clears `alertState=Closed` immediately after Traffic Manager shows "Online", then re-enables the alert rule. This prevents the Azure Function from being triggered again during secondary cleanup.

## Troubleshooting

### Check alert status

```bash
# Get subscription ID
SUB_ID=$(az account show --query id -o tsv)

# Check fired alerts
az rest --method get \
  --uri "https://management.azure.com/subscriptions/${SUB_ID}/providers/Microsoft.AlertsManagement/alerts?api-version=2019-05-05-preview" \
  -o json | jq '.value[] | select(.properties.essentials.monitorCondition == "Fired") | {alertState, monitorCondition}'
```

### Check Traffic Manager health

```bash
az network traffic-manager endpoint list \
  --resource-group z072ef-drpri-rg \
  --profile-name z072ef-drpri-dr-tm \
  -o table
```

### Close an alert manually

```bash
# Get the alert ID from the query above, then:
az rest --method post \
  --uri "https://management.azure.com<alert-id>/changeState?api-version=2019-05-05-preview&newState=Closed" \
  --body '{}'
```

### Storage deletion fails with SSL error

The script handles this automatically, but if you see `SSL: CERTIFICATE_VERIFY_FAILED`, it's because of a corporate proxy. The script uses `AZURE_CLI_DISABLE_CONNECTION_VERIFICATION=1` for Data Lake commands.

### kubectl context not found

```bash
# List available contexts
kubectl config get-contexts

# Get credentials from Azure
az aks get-credentials --resource-group my-rg --name my-cluster
```

## Environment Variables

| Variable | Default | Description |
|----------|---------|-------------|
| `NAMESPACE` | `logging` | LogScale namespace |
| `FAILOVER_TIMEOUT_SECONDS` | `600` | Max wait time for failover |
| `DEBUG` | `0` | Set to `1` for verbose output |

## Related Docs

- [DR Operation Guide](https://library.humio.com/deployment/dr-azure-operations.html)
- [Azure DR Technical Reference](https://library.humio.com/deployment/dr-azure-technical.html)
