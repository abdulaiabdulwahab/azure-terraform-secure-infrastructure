# Cleanup Runbook — Development, Staging, Production, and Azure Backup

> **DANGER — DESTRUCTIVE OPERATIONS.** Use only for an explicitly disposable Project 1 lab after reviewing the resources, backup retention requirements and correct subscription. **Never delete production data or recovery points that must be retained.** An Azure Backup vault or restore point collection can outlive the main application resource group.

## 0. Cleanup order and safety gates

1. Confirm subscription and that each environment belongs solely to this lab.
2. Reinitialize Terraform to the **matching** environment backend key; inspect tracked resource group and proposed destroy plan.
3. Run Terraform-managed destroy for each environment that was actually deployed.
4. Inspect backup dependencies and any leftover Azure resources. Resolve protected or soft-deleted recovery items through Azure Backup's supported process.
5. Inspect any backup-managed `AzureBackupRG_*` groups and restore point collections, **by source VM identity**, before deleting project-specific collections.
6. Delete a leftover lab application resource group only after verifying it contains no unrelated workloads and backup dependencies are resolved.
7. Remove the shared Terraform backend **last**, and only if it is dedicated to this project and no state is needed.

**Do not** disable state locking, delete `.tfstate`, or run wholesale deletion commands against all Azure Backup resource groups.

## 1. Sign in and set variables

```bash
az login
az account set --subscription '<YOUR_SUBSCRIPTION_ID>'
export MSYS_NO_PATHCONV=1
export ARM_SUBSCRIPTION_ID="$(az account show --query id -o tsv)"
export TF_VAR_subscription_id="$ARM_SUBSCRIPTION_ID"

# Backend belongs outside the application resource groups.
export STATE_RG='rg-iaclab-tfstate'
az storage account list -g "$STATE_RG" --query '[].name' -o table
export STATE_STORAGE='<EXISTING_STATE_ACCOUNT_NAME>'
```

**Before continuing:** confirm that `$STATE_STORAGE` is the **existing** storage account holding the project's `tfstate` container. Do not regenerate a random account name.

```bash
az storage blob list --account-name "$STATE_STORAGE" \
  --container-name tfstate --auth-mode login \
  --query '[].name' -o table
```

You may see `dev/terraform.tfstate`, `staging/terraform.tfstate` and `prod/terraform.tfstate`. A missing blob can mean the environment was never deployed; verify Azure before assuming it is safe to delete anything.

## 2. Destroy development

```bash
export ENV='dev'
export EXPECTED_RG="rg-iaclab-$ENV"

terraform init -reconfigure \
  -backend-config="resource_group_name=$STATE_RG" \
  -backend-config="storage_account_name=$STATE_STORAGE" \
  -backend-config='container_name=tfstate' \
  -backend-config="key=$ENV/terraform.tfstate"

terraform state list
terraform state show azurerm_resource_group.app
```

**Gate:** `terraform state show` must display `rg-iaclab-dev`. If the state is empty or points to another group, **stop** and investigate; do not produce a destroy plan from the wrong state.

```bash
terraform plan -destroy -var-file="envs/$ENV.tfvars" -out="$ENV-destroy.tfplan"
terraform show -no-color "$ENV-destroy.tfplan"
# Apply only after confirming this is the desired lab environment:
terraform apply "$ENV-destroy.tfplan"

az group exists --name "$EXPECTED_RG"
```

Expected group result **after complete teardown**: `false`.

## 3. Destroy staging

Run this separately, using a different state key and variables:

```bash
export ENV='staging'
export EXPECTED_RG="rg-iaclab-$ENV"

terraform init -reconfigure \
  -backend-config="resource_group_name=$STATE_RG" \
  -backend-config="storage_account_name=$STATE_STORAGE" \
  -backend-config='container_name=tfstate' \
  -backend-config="key=$ENV/terraform.tfstate"

terraform state list
terraform state show azurerm_resource_group.app
# Must show rg-iaclab-staging, or STOP.

terraform plan -destroy -var-file="envs/$ENV.tfvars" -out="$ENV-destroy.tfplan"
terraform show -no-color "$ENV-destroy.tfplan"
terraform apply "$ENV-destroy.tfplan"

az group exists --name "$EXPECTED_RG"
```

If staging was never deployed and there is no staging state/resource group, skip the destroy rather than creating staging infrastructure unnecessarily.

## 4. Destroy production

**Extra safety gate:** confirm no production system or retained backup depends on these resources; in a real production environment, obtain change approval and a validated recovery plan. The following is **only** for a disposable environment using the project naming convention.

```bash
export ENV='prod'
export EXPECTED_RG="rg-iaclab-$ENV"

terraform init -reconfigure \
  -backend-config="resource_group_name=$STATE_RG" \
  -backend-config="storage_account_name=$STATE_STORAGE" \
  -backend-config='container_name=tfstate' \
  -backend-config="key=$ENV/terraform.tfstate"

terraform state list
terraform state show azurerm_resource_group.app
# Must show rg-iaclab-prod, or STOP.

terraform plan -destroy -var-file="envs/$ENV.tfvars" -out="$ENV-destroy.tfplan"
terraform show -no-color "$ENV-destroy.tfplan"
# Only after explicit approval for this exact environment:
terraform apply "$ENV-destroy.tfplan"

az group exists --name "$EXPECTED_RG"
```

Terraform may fail to delete a Recovery Services vault if data was retained, soft-deleted, immutable or otherwise protected. Inspect the remaining resources and handle backup data before retrying; do not keep blindly rerunning destroy.

## 5. Investigate vaults that remain

Inspect environment resource groups and vaults:

```bash
for ENV in dev staging prod; do
  RG="rg-iaclab-$ENV"
  echo "=== $RG ==="
  az resource list -g "$RG" --query '[].{Name:name,Type:type}' -o table
  az backup vault list -g "$RG" --query '[].{Name:name,ResourceGroup:resourceGroup}' -o table
done
```

If a vault exists, list protected backup items (example: staging):

```bash
export RG='rg-iaclab-staging'
export VAULT='rsv-iaclab-staging'

az backup item list -g "$RG" --vault-name "$VAULT" \
  --backup-management-type AzureIaasVM -o table
```

**Preferred process:** Azure Portal → Recovery Services vault → **Backup Items** → select the **correct Project 1 VM** → stop protection / delete backup data **only if authorized** → review vault's deletion guidance. Soft delete, enhanced soft delete, immutability and additional security settings can delay or prevent permanent removal. The vault may contain protected items not visible in the Azure VM list; follow Microsoft's vault deletion checklist. If a Vault is absent, skip its backup commands rather than interpreting `ResourceNotFound` as a failure.

If your organization needs the backups, **retain them** and do not attempt to delete their vault/group.

## 6. Inspect Azure Backup Restore Point Collections

Azure Backup may create an additional Azure-managed group with a name such as `AzureBackupRG_canadacentral_1`, containing `Microsoft.Compute/restorePointCollections`. That group **can be shared** across other protected VMs. Do not assume it belongs to Project 1 because its region matches.

```bash
# Find backup-created groups.
az group list \
  --query "[?starts_with(name, 'AzureBackupRG_')].{Name:name,Location:location}" \
  -o table

# Discover restore point collections across the subscription.
az resource list \
  --resource-type Microsoft.Compute/restorePointCollections \
  --query '[].{Name:name,ResourceGroup:resourceGroup,Id:id}' -o table
```

For a **single** candidate collection, copy its *exact* Azure resource-group and collection names, then inspect its source VM and restore points:

```bash
export RPC_RG='<EXACT_BACKUP_RESOURCE_GROUP>'
export RPC_NAME='<EXACT_COLLECTION_NAME>'

az restore-point collection show \
  --resource-group "$RPC_RG" \
  --collection-name "$RPC_NAME" \
  --restore-points -o jsonc
```

**Gate:** Confirm the collection belongs specifically to `vm-iaclab-dev`, `vm-iaclab-staging`, or `vm-iaclab-prod` in the right subscription and resource group; confirm Azure Backup is no longer actively using it and its restore points may legally be discarded. If uncertain, leave it in place.

Only when all conditions are met, delete the **individual** collection:

```bash
# DESTRUCTIVE: deletes this collection and all restore points inside it.
az restore-point collection delete \
  --resource-group "$RPC_RG" \
  --collection-name "$RPC_NAME" \
  --yes
```

Do **not** delete every collection or blindly delete the entire `AzureBackupRG_*` group. After the collection operation, inspect remaining resources:

```bash
az resource list -g "$RPC_RG" -o table
```

Only if the Azure Backup-managed group is **empty**, dedicated to now-deleted lab resources, and is not needed elsewhere, you may remove that group:

```bash
# DESTRUCTIVE: only after checking the group is safe to remove.
az group delete --name "$RPC_RG" --yes
```

Depending on backup retention/soft-delete state, Azure may prevent these operations until protection expires or is formally removed.

## 7. Manual fallback for orphaned application resource groups

If Terraform could not remove a group because of *untracked* resources, identify the group's contents and confirm the group is wholly dedicated to this disposable lab before issuing group deletion:

```bash
export RG='rg-iaclab-staging'  # Or rg-iaclab-dev / rg-iaclab-prod.
az resource list -g "$RG" -o table
```

After backup data and other dependencies are addressed, and **only after reviewing all contents**:

```bash
# DESTRUCTIVE: replaces remaining resources in this specific lab group.
az group delete --name "$RG" --yes
az group exists --name "$RG"
```

If a group was manually deleted while state still lists its resources, the state is stale; do not delete the backend until you have reconciled environment state and confirmed there is nothing left to manage.

## 8. Final resource checks

```bash
az group list \
  --query "[?name=='rg-iaclab-dev' || name=='rg-iaclab-staging' || name=='rg-iaclab-prod'].name" \
  -o table

az resource list \
  --resource-type Microsoft.Compute/restorePointCollections \
  --query '[].{Name:name,ResourceGroup:resourceGroup}' -o table

az group list \
  --query "[?starts_with(name, 'AzureBackupRG_')].name" -o table
```

Remaining backup-managed collections may legitimately belong to **other projects**; their mere presence does not mean Project 1 cleanup failed.

## 9. Delete the state backend **last**

Only if **all** environments and residual dependencies are gone, you no longer require recovery state, and `rg-iaclab-tfstate` is **exclusive** to Project 1:

```bash
az resource list -g "$STATE_RG" -o table
az storage blob list --account-name "$STATE_STORAGE" \
  --container-name tfstate --auth-mode login \
  --query '[].name' -o table

# DESTRUCTIVE: erases remote Terraform state history and its storage.
az group delete --name "$STATE_RG" --yes
az group exists --name "$STATE_RG"
```

If that backend serves another project, **never** delete it as part of this lab's cleanup.

Remove local saved plans after teardown:

```bash
rm -f dev.tfplan staging.tfplan prod.tfplan
rm -f dev-destroy.tfplan staging-destroy.tfplan prod-destroy.tfplan
rm -f dev-b2s-new.tfplan
rm -rf .terraform  # Optional: only Terraform local working metadata.
```

Keep `.tf`, public example `.tfvars`, docs and `.terraform.lock.hcl` for GitHub. Never publish real state files or SSH private keys.

## References

- [Microsoft: Delete a Recovery Services vault](https://learn.microsoft.com/en-us/azure/backup/backup-azure-delete-vault)
- [Microsoft: Manage Azure Backup soft delete](https://learn.microsoft.com/en-us/azure/backup/backup-azure-enhanced-soft-delete-configure-manage)
- [Microsoft: Backup-created restore point collections](https://learn.microsoft.com/en-us/troubleshoot/azure/virtual-machines/windows/move-resources-backup-error)
- [Azure CLI: Restore point collections](https://learn.microsoft.com/en-us/cli/azure/restore-point/collection)
