# Troubleshooting — Real Issues Encountered in Project 1

This document records failure modes seen while working through the Azure Terraform lab. A successful explanation or workaround **does not** prove a later deployment succeeded. Save command outputs and screenshots before marking an issue resolved in your portfolio.

## Fast diagnostic workflow

Start in the folder containing `versions.tf`:

```bash
pwd
terraform version
az account show --query '{subscription:id,tenant:tenantId}' -o jsonc
terraform validate
terraform state list
```

For saved-plan issues, inspect the exact binary plan you intend to apply:

```bash
terraform show -no-color dev.tfplan | grep -A 80 'azurerm_linux_virtual_machine.private_vm'
```

Do not paste access tokens, full Terraform state, private keys or sensitive identifiers into public GitHub issues/screenshots.

## 1. AzureRM provider: invalid combination of backup arguments

**Error (observed):**

```text
Error: Invalid combination of arguments
"features.0.recovery_service.0.vm_backup_stop_protection_and_retain_data_on_destroy":
one of [stop_protection..., suspend_protection...] must be specified
```

**Cause:** The AzureRM provider's Recovery Services features schema requires an explicit choice between backup-protection behaviors for the installed provider version. The original ZIP's `versions.tf` contained only `purge_protected_items_from_vault_on_destroy`, so validation failed.

**Correction applied to provider configuration for this lab:**

```hcl
provider "azurerm" {
  subscription_id = var.subscription_id
  features {
    recovery_service {
      vm_backup_stop_protection_and_retain_data_on_destroy = true
      purge_protected_items_from_vault_on_destroy          = true
    }
  }
}
```

Use **one** of `vm_backup_stop_protection_and_retain_data_on_destroy` and `vm_backup_suspend_protection_and_retain_data_on_destroy`, not both. This example chooses to **retain** backup data when VM protection stops. That choice may keep resources or recoverable data after `terraform destroy`; do not assume the vault can then be deleted immediately.

```bash
terraform fmt -recursive
terraform validate
```

**Verification:** `Success! The configuration is valid.` from the actual environment. A valid configuration does not guarantee provider permissions or regional resource capacity.

## 2. `400 InvalidParameter: imageReference.sku`

**Error (observed):** Azure rejected the Ubuntu image SKU during Linux VM creation.

**Possible causes:** The full publisher/offer/SKU/version tuple is not resolvable for the selected region/subscription, an incompatible VM/image configuration, or applying a saved plan containing an older SKU. Seeing a SKU in `list-skus` is **not** proof that the full image and VM configuration can be deployed.

**Inspect available catalog entries:**

```bash
az vm image list-skus \
  --location canadacentral \
  --publisher Canonical \
  --offer 0001-com-ubuntu-server-jammy -o table

az vm image show \
  --location canadacentral \
  --urn Canonical:0001-com-ubuntu-server-jammy:22_04-lts:latest -o jsonc
```

The lab saw these listed SKUs: `22_04-lts`, `22_04-lts-arm64`, `22_04-lts-gen2`. Do not substitute the ARM64 SKU for an x64 VM size. If you change `source_image_reference` in `compute.tf`, generate a **new** Terraform plan. Compare the planned image fields to the ones you queried:

```bash
terraform plan -var-file=envs/dev.tfvars -out=dev-fresh.tfplan
terraform show -no-color dev-fresh.tfplan | grep -A 7 'source_image_reference'
```

**Resolution status:** The subsequent observed failure changed to a VM capacity error, which indicates the earlier image error was no longer the *reported* blocker for that attempt; it does not prove a successful VM deployment.

## 3. `409 SkuNotAvailable: Standard_B1s` in Canada Central

**Error (observed):**

```text
SkuNotAvailable: Following SKUs have failed for Capacity Restrictions: Standard_B1s
```

**Cause:** Azure could not satisfy the VM size request in Canada Central at that time. This is not a Terraform syntax issue. A SKU without subscription restrictions still may lack live regional/zone capacity.

**Check candidate VM sizes:**

```bash
az vm list-skus \
  --location canadacentral \
  --resource-type virtualMachines \
  --size Standard_B --all -o table
```

Select a compatible size actually permitted for your subscription, such as `Standard_B2s` **only if available**, and update `envs/dev.tfvars`:

```hcl
vm_size = "Standard_B2s"
```

Ensure `compute.tf` uses `size = var.vm_size`, not a hardcoded VM size. Recreate the plan and inspect it:

```bash
rm -f dev-b2s-new.tfplan
terraform plan -var-file=envs/dev.tfvars \
  -var='vm_size=Standard_B2s' \
  -out=dev-b2s-new.tfplan
terraform show -no-color dev-b2s-new.tfplan \
  | grep -A 80 'azurerm_linux_virtual_machine.private_vm' \
  | grep 'size *='
```

Expected in the new plan: `size = "Standard_B2s"`. **Do not apply** if it still shows the wrong VM size. If the new size is also capacity-constrained, test another permitted size or carefully plan a location change (which can replace existing resources). Changing regions is not a risk-free retry.

## 4. Still seeing the old VM size after editing `.tfvars`

**Cause:** Applying an old saved `.tfplan`, wrong `.tfvars` file, or a hardcoded `compute.tf` size. Terraform saved plans preserve the values they were built with.

```bash
grep -n 'vm_size' envs/dev.tfvars
grep -n 'size' compute.tf
grep -Rn 'Standard_B1s' --include='*.tf' --include='*.tfvars' .

terraform plan -var-file=envs/dev.tfvars \
  -var='vm_size=Standard_B2s' -out=dev-b2s-new.tfplan
terraform show -no-color dev-b2s-new.tfplan | grep 'Standard_B2s'
terraform apply dev-b2s-new.tfplan
```

The CLI `-var` is a deliberate one-time override; keep the permanent `.tfvars` aligned to avoid surprises next time. Changing the plan filename helps eliminate confusion.

If the error refers to an old size **after** a verified new plan is applied, inspect a failed/partially created Azure VM and its provisioning state:

```bash
az vm show -g rg-iaclab-dev -n vm-iaclab-dev \
  --query '{name:name,size:hardwareProfile.vmSize,state:provisioningState}' -o jsonc
```

Do not delete a possibly orphaned VM until you have confirmed that it belongs to this project and understood its state/dependencies.

## 5. Azure Blob state backend: `403 AuthorizationPermissionMismatch`

**Possible causes:** Your CLI identity lacks blob data-plane access; RBAC has not propagated; wrong storage account/container; state account firewall restrictions.

```bash
az account show -o table
az storage account show -g rg-iaclab-tfstate -n "$STATE_STORAGE" \
  --query '{name:name,publicNetworkAccess:publicNetworkAccess}' -o jsonc
az storage blob list --account-name "$STATE_STORAGE" \
  --container-name tfstate --auth-mode login -o table
```

Check whether the signed-in **user or service principal** has `Storage Blob Data Contributor` at the appropriate scope. The management-plane `Contributor` role alone does not provide blob data-plane permissions. Prefer Microsoft Entra authentication and wait for access assignment propagation. Avoid switching to storage keys or bypassing security controls for a quick workaround.

## 6. Azure role assignment `AuthorizationFailed`

The `azurerm_role_assignment.deployer_blob_data` resource grants the deployer access to the diagnostics account. Assigning roles requires a role such as `Owner` or appropriately scoped `Role Based Access Control Administrator`; a regular subscription `Contributor` may create resources but lack `Microsoft.Authorization/roleAssignments/write`. Obtain approved permissions or have an administrator create the data-role assignment.

## 7. Subscription ID / Git Bash path failures

- `MissingSubscription`: export `ARM_SUBSCRIPTION_ID` and `TF_VAR_subscription_id`, and verify `az account show`.
- MFA/Entra login prompts: use the approved interactive login; do not attempt `az login --identity` on an ordinary Windows workstation unless it actually has a managed identity.
- Resource IDs rewritten as `C:/Program Files/Git/...`: run `export MSYS_NO_PATHCONV=1` in Git Bash.

## 8. State lock cannot be acquired

A valid Terraform run holds a state lock. Check for another running Terraform process before retrying. Do **not** use `-lock=false` to work around normal contention. Force-unlock only after confirming no active process owns the lock, and keep a documented reason for doing so.

## 9. VM exists in Azure but Terraform apply failed

A failed Azure create operation may leave disks/NICs or a failed provisioning record. Inspect both Azure and Terraform state:

```bash
terraform state list
az resource list -g rg-iaclab-dev -o table
az vm show -g rg-iaclab-dev -n vm-iaclab-dev -o jsonc
```

Never use `terraform state rm` as a substitute for resource deletion. If Terraform is not tracking an Azure resource, review whether to import it, remove it manually after identifying it, or destroy the dedicated lab group as a carefully reviewed final fallback.

## 10. Recovery Services vault or restore point collection blocks cleanup

Azure Backup can leave protected/soft-deleted items and instant-recovery snapshots in a separate `AzureBackupRG_*` group. They may outlive the Terraform VM/resource group. **Stop/resolve backup protection first**, then inspect backup-managed collections and only remove collections positively identified as belonging to the lab. Do not delete unrelated recovery points or other projects' backup groups.

```bash
az group list \
  --query "[?starts_with(name, 'AzureBackupRG_')].name" -o table

az resource list \
  --resource-type Microsoft.Compute/restorePointCollections \
  --query '[].{Name:name,ResourceGroup:resourceGroup,ID:id}' -o table
```

See [Cleanup](cleanup.md) for the safe order. Soft delete/immutable vault settings may prevent immediate deletion; follow current Microsoft documentation rather than relying on Terraform provider flags to override data protection.

## 11. Document the issue in your portfolio

For each issue, capture: **symptom → error text → investigation commands → root cause (if confirmed) → change → verification status → what you learned**. It is appropriate to state "not yet verified" when a successful deployment or restore test has not been demonstrated.

## References

- [HashiCorp AzureRM provider features](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/guides/features-block)
- [Terraform AzureRM backend](https://developer.hashicorp.com/terraform/language/backend/azurerm)
- [Azure VM backup with Terraform](https://learn.microsoft.com/en-us/azure/backup/quick-backup-vm-terraform)
- [Azure Backup vault deletion](https://learn.microsoft.com/en-us/azure/backup/backup-azure-delete-vault)
