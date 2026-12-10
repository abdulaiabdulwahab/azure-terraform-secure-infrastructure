# Deployment Guide — Development, Staging, and Production

> Run from the repository root (the folder containing `versions.tf`) using **Windows Git Bash**. Commands are for a **lab**; review cloud charges and deployment permissions. A `.tfvars` file alone does **not** create a separate environment: the backend state key must also change.

## 1. Prerequisites

- Azure subscription with permissions to create resources and **assign RBAC roles** (`azurerm_role_assignment` is used by this project).
- Azure CLI, Terraform CLI >= 1.6, Git Bash, Git, OpenSSH (`ssh-keygen`) and VS Code (optional).
- Sufficient Azure regional VM capacity and subscription quota.
- No local secrets, `.tfstate` or saved plan files checked into Git.

```bash
az version
terraform version
git --version
```

**Note about the archived project:** `versions.tf` in the original project ZIP has an incomplete AzureRM `recovery_service` block. If `terraform validate` reports an **invalid combination of arguments**, add the missing property as described in Step 3. This guide does not assume the archive has already been fixed.

## 2. Sign in and generate an SSH key

```bash
az login
az account list --output table
az account set --subscription '<YOUR_SUBSCRIPTION_ID>'

export ARM_SUBSCRIPTION_ID="$(az account show --query id -o tsv)"
export TF_VAR_subscription_id="$ARM_SUBSCRIPTION_ID"
export MSYS_NO_PATHCONV=1  # Prevent Git Bash from rewriting Azure resource IDs.

mkdir -p "$HOME/.ssh"
# Skip generation if you already have the correct public/private pair.
ssh-keygen -t ed25519 -f "$HOME/.ssh/azure-iac-lab" -N ''
```

Only the `.pub` file is read by Terraform. Never commit or share the private key. If you used a custom public-key filename, change `ssh_public_key_path` in the corresponding environment's `.tfvars` file.

## 3. Correct the AzureRM Recovery Services provider configuration

The original lab source uses `azurerm ~> 4.0`. Some resolved AzureRM 4.x versions require exactly one of the two backup-protection-on-destroy behaviors to be explicitly specified. To reflect the **data-retention choice** used during the lab troubleshooting, make the provider block in `versions.tf`:

```hcl
provider "azurerm" {
  subscription_id = var.subscription_id

  features {
    recovery_service {
      # Retain recovery data when VM backup protection is removed.
      # This can block disposable-lab vault teardown until backup data is handled.
      vm_backup_stop_protection_and_retain_data_on_destroy = true
      purge_protected_items_from_vault_on_destroy          = true
    }
  }
}
```

**Do not specify both** `vm_backup_stop_protection_and_retain_data_on_destroy` and `vm_backup_suspend_protection_and_retain_data_on_destroy`. They are mutually alternative behaviors. Retaining backup data and setting a vault purge preference does **not** guarantee cleanup of retained/soft-deleted backups; consult [cleanup.md](cleanup.md) before destruction. For an actual production workload, decide recovery-point retention under organizational policy rather than copying lab cleanup settings.

## 4. Bootstrap the dedicated remote state backend (one time)

This account is **outside** the application Terraform resource groups and must be created first.

```bash
export STATE_RG='rg-iaclab-tfstate'
export LOCATION='canadacentral'
export STATE_STORAGE="sttfiac$(openssl rand -hex 5)"

echo "Save this state account name: $STATE_STORAGE"

az group create --name "$STATE_RG" --location "$LOCATION"

az storage account create \
  --name "$STATE_STORAGE" \
  --resource-group "$STATE_RG" \
  --location "$LOCATION" \
  --sku Standard_LRS --kind StorageV2 \
  --min-tls-version TLS1_2 --https-only true \
  --allow-blob-public-access false \
  --allow-shared-key-access false
```

Grant the signed-in user blob data access (requires RBAC role-assignment permissions):

```bash
export MY_OBJECT_ID="$(az ad signed-in-user show --query id -o tsv)"
export STATE_STORAGE_ID="$(az storage account show \
  -g "$STATE_RG" -n "$STATE_STORAGE" --query id -o tsv)"

az role assignment create \
  --assignee-object-id "$MY_OBJECT_ID" \
  --assignee-principal-type User \
  --role 'Storage Blob Data Contributor' \
  --scope "$STATE_STORAGE_ID"

# Retry after access has propagated if you initially get a 403.
az storage container create \
  --name tfstate --account-name "$STATE_STORAGE" \
  --auth-mode login --public-access off

az storage account blob-service-properties update \
  --resource-group "$STATE_RG" \
  --account-name "$STATE_STORAGE" \
  --enable-versioning true
```

If your terminal closes, recover the **existing** state account name with:

```bash
export STATE_RG='rg-iaclab-tfstate'
az storage account list -g "$STATE_RG" --query '[].name' -o table
export STATE_STORAGE='<EXISTING_STATE_ACCOUNT_NAME>'
```

Do **not** generate a new storage name when resuming an existing deployment. For production, limit data RBAC to the state container and use dedicated identities/state storage. The backend `storage_account_name`, `container_name` and `key` are configured at `terraform init`, not through regular `-var` arguments.

## 5. Confirm image and capacity before planning

The original example uses the Ubuntu 22.04 Jammy offer and `22_04-lts-gen2` image SKU in `compute.tf`, and `Standard_B1s` in the `.tfvars` examples. Earlier attempts experienced both an `imageReference.sku` error and `Standard_B1s` regional capacity restrictions.

```bash
# Inspect valid image SKUs for the actual offer and region.
az vm image list-skus \
  --location canadacentral \
  --publisher Canonical \
  --offer 0001-com-ubuntu-server-jammy \
  -o table

# Confirm that the full URN resolves. Change the SKU if you change compute.tf.
az vm image show \
  --location canadacentral \
  --urn Canonical:0001-com-ubuntu-server-jammy:22_04-lts-gen2:latest \
  -o jsonc

# See SKU restrictions and available offerings; this cannot guarantee live capacity.
az vm list-skus \
  --location canadacentral \
  --resource-type virtualMachines \
  --size Standard_B \
  --all -o table
```

If you need to change VM size, edit the environment's `.tfvars`, for example `vm_size = "Standard_B2s"`, **only if** the size is permitted and suitable. `Standard_B2s` is not guaranteed to be available. Do not change the overall region casually after infrastructure already exists; location changes often require resource replacement.

## 6. Initialize and deploy an environment

Set these values before the environment-specific commands:

```bash
# Keep auth and STATE_STORAGE values from the preceding steps.
export STATE_RG='rg-iaclab-tfstate'
export MSYS_NO_PATHCONV=1
export ARM_SUBSCRIPTION_ID="$(az account show --query id -o tsv)"
export TF_VAR_subscription_id="$ARM_SUBSCRIPTION_ID"
```

### Development

```bash
terraform init -reconfigure \
  -backend-config="resource_group_name=$STATE_RG" \
  -backend-config="storage_account_name=$STATE_STORAGE" \
  -backend-config='container_name=tfstate' \
  -backend-config='key=dev/terraform.tfstate'

terraform fmt -recursive
terraform validate
terraform plan -var-file='envs/dev.tfvars' -out='dev.tfplan'
terraform show -no-color dev.tfplan  # Review network, image and VM size.
terraform apply dev.tfplan
```

### Staging

**Verify that development is not still being managed from this shell before switching.**

```bash
terraform init -reconfigure \
  -backend-config="resource_group_name=$STATE_RG" \
  -backend-config="storage_account_name=$STATE_STORAGE" \
  -backend-config='container_name=tfstate' \
  -backend-config='key=staging/terraform.tfstate'

terraform validate
terraform plan -var-file='envs/staging.tfvars' -out='staging.tfplan'
terraform show -no-color staging.tfplan
terraform apply staging.tfplan
```

### Production (lab example only)

```bash
terraform init -reconfigure \
  -backend-config="resource_group_name=$STATE_RG" \
  -backend-config="storage_account_name=$STATE_STORAGE" \
  -backend-config='container_name=tfstate' \
  -backend-config='key=prod/terraform.tfstate'

terraform validate
terraform plan -var-file='envs/prod.tfvars' -out='prod.tfplan'
terraform show -no-color prod.tfplan
# Apply only after explicit review and approval appropriate to the environment:
terraform apply prod.tfplan
```

**Never apply an old saved plan.** After editing `compute.tf`, `variables.tf`, or `.tfvars`, run `terraform plan` again, using a new filename if necessary. Existing managed resources should be reconciled from the *correct* backend state. The presence of a `.tfvars` file does not establish that the environment has been deployed.

## 7. Validate a successful deployment

**Only run these checks after `terraform apply` succeeds and the VM exists:**

```bash
RG="$(terraform output -raw resource_group_name)"
VM="$(terraform output -raw vm_name)"
VAULT="$(terraform output -raw backup_vault_name)"
APP_STORAGE="$(terraform output -raw storage_account_name)"

az vm show -d -g "$RG" -n "$VM" \
  --query '{private:privateIps,public:publicIps}' -o jsonc

# Determine the NSG name from the environment you deployed:
# dev: nsg-private-iaclab-dev
# staging: nsg-private-iaclab-staging
# prod: nsg-private-iaclab-prod
```

The NSG command above is environment-specific; for a clearer direct check, use the known deployed name, e.g. `nsg-private-iaclab-dev`, `nsg-private-iaclab-staging`, or `nsg-private-iaclab-prod`:

```bash
az network nsg rule list -g "$RG" -n nsg-private-iaclab-dev -o table

# Management-plane VM execution without adding public SSH access:
az vm run-command invoke -g "$RG" -n "$VM" \
  --command-id RunShellScript \
  --scripts 'hostname; uname -r; curl -I https://www.microsoft.com'

# Confirm the expected environment state blob exists:
az storage blob list \
  --account-name "$STATE_STORAGE" \
  --container-name tfstate --auth-mode login -o table

# Inspect backup items/jobs; a policy alone does not prove a recovery point exists.
az backup item list -g "$RG" --vault-name "$VAULT" \
  --backup-management-type AzureIaasVM -o table
az backup job list -g "$RG" --vault-name "$VAULT" -o table
```

For a demo, capture a real `terraform plan`, `terraform apply`, VM NIC public-IP check and completed backup job. If the VM deployment fails, do **not** claim these checks were passed. See [Troubleshooting](troubleshooting.md).

## 8. Cost and cleanup

NAT Gateway, VM, disks, storage and backup can incur charges. When finished, use [Cleanup](cleanup.md) for each state key, then inspect backup-managed restore point collections. **Delete the state backend only after all environments are gone.**

## References

- [Terraform AzureRM backend](https://developer.hashicorp.com/terraform/language/backend/azurerm)
- [Azure VM SKU restrictions and sizes](https://learn.microsoft.com/en-us/azure/virtual-machines/sizes/overview)
- [Azure VM Backup with Terraform](https://learn.microsoft.com/en-us/azure/backup/quick-backup-vm-terraform)
