# Step-by-step lab: Azure private infrastructure with Terraform

> Shell: Windows Git Bash. Keep all environment variables in the same shell.
> Prerequisites: Azure CLI, Terraform >= 1.6, ssh-keygen, Git, Azure account
> with resource deployment plus role-assignment permission. Charges apply.

## 1. Azure authentication and SSH key

```bash
az login
az account list -o table
az account set --subscription '<YOUR-SUBSCRIPTION-ID>'
export ARM_SUBSCRIPTION_ID="$(az account show --query id -o tsv)"
export TF_VAR_subscription_id="$ARM_SUBSCRIPTION_ID"
export MSYS_NO_PATHCONV=1  # Prevent Git Bash from rewriting Azure resource IDs.
mkdir -p "$HOME/.ssh"
ssh-keygen -t ed25519 -f "$HOME/.ssh/azure-iac-lab" -N ''
```

The `.pub` file is the only SSH key loaded by Terraform. Store the private
file securely. Never commit it.

## 2. Bootstrap a separate remote state account

```bash
export STATE_RG='rg-iaclab-tfstate'
export STATE_STORAGE="sttfiac$(openssl rand -hex 5)"
export LOCATION='canadacentral'

az group create --name "$STATE_RG" --location "$LOCATION"
az storage account create \
  --resource-group "$STATE_RG" --name "$STATE_STORAGE" \
  --location "$LOCATION" --sku Standard_LRS --kind StorageV2 \
  --min-tls-version TLS1_2 --https-only true \
  --allow-blob-public-access false --allow-shared-key-access false

export MY_OBJECT_ID="$(az ad signed-in-user show --query id -o tsv)"
export STATE_STORAGE_ID="$(az storage account show -g "$STATE_RG" -n "$STATE_STORAGE" --query id -o tsv)"

az role assignment create \
  --assignee-object-id "$MY_OBJECT_ID" --assignee-principal-type User \
  --role 'Storage Blob Data Contributor' --scope "$STATE_STORAGE_ID"

# Roles can take several minutes to propagate before this works.
az storage container create \
  --account-name "$STATE_STORAGE" --name tfstate \
  --auth-mode login --public-access off

az storage account blob-service-properties update \
  --resource-group "$STATE_RG" --account-name "$STATE_STORAGE" \
  --enable-versioning true
```

If `az ad signed-in-user show` fails because of a tenant/MFA issue, sign in
again and obtain your own Entra **Object ID** from Entra ID > Users; set
`MY_OBJECT_ID` to that value, then continue. Do not use your subscription ID
as your object ID. Only users with role assignment permission (Owner or
Role Based Access Control Administrator etc.) can run the role assignment.

The bootstrap account must stay provisioned while state files exist.
For stricter production RBAC, scope the data-role grant to the `tfstate`
container after it has been created.

## 3. Initialize and deploy development

Run these from the directory containing the `.tf` files. The backend config
is supplied at `terraform init` time, not through ordinary Terraform variables.

```bash
terraform init -reconfigure \
  -backend-config="storage_account_name=$STATE_STORAGE" \
  -backend-config='container_name=tfstate' \
  -backend-config='key=dev/terraform.tfstate'

terraform fmt -recursive
terraform validate
terraform plan -var-file='envs/dev.tfvars' -out='dev.tfplan'
terraform apply 'dev.tfplan'
terraform output
```

The plan is applied from its saved binary so it is exactly the reviewed plan.
Do not commit plan files, state files, or `.terraform/` to Git.

## 4. Test the deployment

```bash
RG="$(terraform output -raw resource_group_name)"
VM="$(terraform output -raw vm_name)"
VAULT="$(terraform output -raw backup_vault_name)"
APP_STORAGE="$(terraform output -raw storage_account_name)"

az vm show -d --resource-group "$RG" --name "$VM" \
  --query '{private:privateIps,public:publicIps}' -o jsonc

az network nsg rule list \
  --resource-group "$RG" --nsg-name 'nsg-private-iaclab-dev' \
  --output table

az vm run-command invoke \
  --resource-group "$RG" --name "$VM" \
  --command-id RunShellScript \
  --scripts 'hostname; uname -r; curl -I https://www.microsoft.com'

# Allow time for the deployer's data-access role to propagate.
echo 'This is a sample file backup.' > sample-backup.txt
az storage blob upload --account-name "$APP_STORAGE" \
  --container-name backups --name sample-backup.txt \
  --file sample-backup.txt --auth-mode login --overwrite true
az storage blob list --account-name "$APP_STORAGE" \
  --container-name backups --auth-mode login -o table

# Optional: request an initial Azure VM recovery point.
az backup protection backup-now \
  --resource-group "$RG" --vault-name "$VAULT" \
  --container-name "$VM" --item-name "$VM" \
  --backup-management-type AzureIaasVM
az backup job list --resource-group "$RG" --vault-name "$VAULT" -o table
```

In the portal open **Virtual machines > your VM > Boot diagnostics** for boot
logs, and **Recovery Services vault > Backup items** for VM protection.
The `logs` container is not the VM's boot-diagnostics container. It is an
empty private container reserved for future application log exports.

## 5. Repeat for staging and production

Staging (new **state key** and staging variables):

```bash
terraform init -reconfigure \
  -backend-config="storage_account_name=$STATE_STORAGE" \
  -backend-config='container_name=tfstate' \
  -backend-config='key=staging/terraform.tfstate'
terraform plan -var-file='envs/staging.tfvars' -out='staging.tfplan'
terraform apply staging.tfplan
```

Production (a separate state key and production variables):

```bash
terraform init -reconfigure \
  -backend-config="storage_account_name=$STATE_STORAGE" \
  -backend-config='container_name=tfstate' \
  -backend-config='key=prod/terraform.tfstate'
terraform plan -var-file='envs/prod.tfvars' -out='prod.tfplan'
terraform apply prod.tfplan
```

Using the same shared state account is for lab simplicity. Real production
should generally separate credentials, subscriptions, approval boundaries,
and ideally state storage to reduce blast radius. **Do not switch only the
tfvars file without switching the backend state key.**

## 6. Troubleshooting

- `AuthorizationFailed` on role assignment: request authorized RBAC elevation.
- `403` with blob `--auth-mode login`: verify Storage Blob Data Contributor,
  propagation time, Azure identity, and storage firewall.
- `MissingSubscription`: run `az account set` and re-export both subscription
  variables; Git Bash requires `MSYS_NO_PATHCONV=1` for Azure IDs.
- `VMSizeNotAvailable` or quota: set another SKU in the environment tfvars.
- Provider version conflicts: run `terraform init -upgrade` only after
  reviewing impact; this project constrains azurerm to 4.x.
- Terraform reports a state lock: wait for active runs to finish; avoid
  `-lock=false` and only consider force-unlock after verifying no active run.
- Azure Run Command fails: check VM provisioning, agent and outbound NAT.
- Vault removal fails on destroy: Azure Backup soft-delete/retained items
  prevent vault deletion; follow Azure's documented backup-vault cleanup
  process. Never disable protection or purge backups on production resources.

## 7. Cleanup and budget

Switch to each environment's own state key and run the matching destroy:

```bash
terraform destroy -var-file='envs/dev.tfvars'
```

Do the same for staging and prod **only if you deployed them**; check that
Azure resources and backup items are deleted. Destroying resources can fail
while Recovery Services vault data is retained or soft-deleted. Manually
clean residual dependencies using Azure Backup's current documented flow.

Only after *all* environment states have been destroyed and you no longer
need those states:

```bash
az group delete --name "$STATE_RG" --yes
```

**Do not delete the backend group before destroying Terraform-managed stacks.**
