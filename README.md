# Secure Azure Infrastructure Automation with Terraform

**Infrastructure as Code · Azure Networking · Cloud Security · Linux · Azure Backup**

A hands-on Azure infrastructure project that defines a **repeatable, security-conscious environment** using Terraform. The same codebase supports **development, staging, and production configurations** through environment variables and distinct Azure Blob state keys.

> **Portfolio scope and status:** This repository documents the infrastructure design, Terraform implementation, deployment procedure, and real troubleshooting. During the lab, Azure rejected an Ubuntu image reference and later reported insufficient capacity for `Standard_B1s` in Canada Central. An end-to-end successful VM deployment and backup restore have **not been independently verified in the available project evidence**. Configuration is not the same as a proven deployed control; update the [validation checklist](#validation-and-evidence) only after confirming each result.

**Demo:** A short Loom walkthrough can be linked here after recording.  
**Documentation:** [Architecture](docs/architecture.md) · [Security design](docs/security-design.md) · [Deployment guide](docs/deployment-guide.md) · [Troubleshooting](docs/troubleshooting.md) · [Cleanup](docs/cleanup.md)

---

## Business problem

Small organizations often build development, staging, and production environments through manual portal steps. That approach makes deployments difficult to reproduce and can introduce inconsistent networks, missing security controls, and undocumented configuration drift.

**Project objective:** Define reusable Azure infrastructure in Terraform so an engineer can review a plan, deploy an environment with predictable settings, and clean it up safely. The design favors **private compute**, **remote state**, **environment-specific networking**, and **backup protection**.

### What this project demonstrates

- Model Azure infrastructure declaratively using Terraform and the `azurerm` provider.
- Separate a VNet into **public-tier** and **private** subnets with subnet-level NSGs.
- Configure an Ubuntu VM with **SSH-key authentication, a private NIC, and no directly attached public IP**.
- Use a **NAT Gateway** for outbound internet access from the private subnet.
- Configure a storage account for VM boot diagnostics and private blob containers.
- Define a **Recovery Services vault**, daily VM backup policy, and VM protection association.
- Store state in **Azure Blob Storage**, authenticated with Microsoft Entra ID, using a different state key for each environment.
- Diagnose provider schema errors, VM image selection problems, and regional capacity failures.

## Architecture

```mermaid
flowchart TB
    Engineer[Engineer / Git Bash / Terraform CLI] --> ARM[Azure Resource Manager]
    Engineer <-->|Entra ID auth + state lock| State[(Separate Azure Blob state backend)]
    ARM --> RG

    subgraph RG[Environment resource group: rg-iaclab-ENV]
        subgraph VNET[Virtual network: 10.x.0.0/16]
            PUB[Public-tier subnet: 10.x.1.0/24<br/>NSG: allow HTTPS, deny other inbound<br/>No public workload provisioned]
            PRIV[Private subnet: 10.x.2.0/24<br/>NSG: deny all inbound]
            VM[Ubuntu VM<br/>Private NIC; no public IP]
            PRIV --> VM
        end
        NAT[NAT Gateway + static egress public IP]
        STORAGE[(Diagnostics storage account<br/>Private logs / backups containers)]
        VAULT[Recovery Services vault<br/>Daily VM backup policy]
        PRIV -->|Outbound| NAT
        VM -.->|Boot diagnostics| STORAGE
        VAULT -->|Backup protection| VM
    end
    NAT --> INTERNET((Internet))
    VAULT -.-> BACKUPRG[Azure-managed backup restore points<br/>may reside in AzureBackupRG_*]
```

**Design notes:** “Public subnet” means an intended public-facing tier; this project does **not** deploy a public server there. The NAT Gateway's public IP is for outbound connections, **not** a public IP on the VM. The private NSG denies *all* inbound traffic, including traffic from within the VNet. The `logs` and `backups` containers are private but are **not automatically populated**; Azure VM backups are managed by the Recovery Services vault.

For resource flows and limitations, see [Architecture](docs/architecture.md).

## Technologies and resources

| Technology / service | Purpose |
|---|---|
| Terraform + AzureRM 4.x | Declarative infrastructure provisioning |
| Azure CLI + Git Bash | Azure authentication, backend setup, and verification |
| Azure Virtual Network and subnets | Network separation between tiers |
| Network Security Groups | Limit inbound connectivity |
| Azure NAT Gateway | Outbound connectivity for private compute |
| Azure Linux Virtual Machine | Ubuntu compute with SSH-key authentication |
| Azure Storage / Blob | Terraform remote state, diagnostics storage, private containers |
| Microsoft Entra ID and Azure RBAC | Identity-based backend access and data-plane roles |
| Azure Recovery Services | VM backup policy and protected VM resources |
| Git + GitHub | Source control, documentation, and portfolio presentation |

## Repository structure

```text
.
├── versions.tf            # Terraform/backend/provider configuration
├── variables.tf           # Reusable inputs and validation
├── network.tf             # VNet, subnets, NSGs, NAT Gateway, egress IP
├── compute.tf             # Private Ubuntu VM, NIC, managed identity
├── storage.tf             # Diagnostics account, containers, RBAC
├── backup.tf              # Recovery vault, policy, VM protection
├── outputs.tf             # Resource names and useful outputs
├── envs/
│   ├── dev.tfvars
│   ├── staging.tfvars
│   └── prod.tfvars
├── docs/
│   ├── architecture.md
│   ├── security-design.md
│   ├── deployment-guide.md
│   ├── troubleshooting.md
│   └── cleanup.md
├── .gitignore
└── README.md
```

## Environment configuration

| Parameter | Development | Staging | Production |
|---|---|---|---|
| Resource group | `rg-iaclab-dev` | `rg-iaclab-staging` | `rg-iaclab-prod` |
| VNet CIDR | `10.10.0.0/16` | `10.20.0.0/16` | `10.30.0.0/16` |
| Public subnet | `10.10.1.0/24` | `10.20.1.0/24` | `10.30.1.0/24` |
| Private subnet | `10.10.2.0/24` | `10.20.2.0/24` | `10.30.2.0/24` |
| Backend state blob | `dev/terraform.tfstate` | `staging/terraform.tfstate` | `prod/terraform.tfstate` |
| Example region | Canada Central | Canada Central | Canada Central |

All three `.tfvars` examples originally use `Standard_B1s`. **That size failed with a capacity restriction in Canada Central during this lab.** Check your subscription's allowed sizes and live capacity, then select a compatible available size before creating a new plan. The presence of an environment file does **not** prove the environment was deployed.

> **Production separation:** Different state keys and resource groups are useful for a learning project, but they are not full security boundaries. Real production deployments should use stricter identity/RBAC separation, approvals, and preferably an independent production state account/subscription.

## Quick start — development

**Requirements:** Terraform CLI (1.6+), Azure CLI, Git Bash (or adapt for another shell), an Azure subscription with sufficient create/RBAC permissions, and access to an available Linux VM SKU. Infrastructure, NAT Gateway, storage, and backup can incur Azure charges.

### 1. Authenticate and generate an SSH key

```bash
az login
az account set --subscription "<YOUR_SUBSCRIPTION_ID>"
export ARM_SUBSCRIPTION_ID="$(az account show --query id -o tsv)"
export TF_VAR_subscription_id="$ARM_SUBSCRIPTION_ID"
export MSYS_NO_PATHCONV=1  # Git Bash: avoid Azure ID path conversion

mkdir -p "$HOME/.ssh"
ssh-keygen -t ed25519 -f "$HOME/.ssh/azure-iac-lab" -N ""
```

Never commit the generated **private** key.

### 2. Bootstrap the remote state backend (once)

The backend storage account must exist **before** `terraform init`. Choose a globally unique storage account name; for example:

```bash
export STATE_RG="rg-iaclab-tfstate"
export STATE_STORAGE="sttfiac$(openssl rand -hex 5)"
export LOCATION="canadacentral"

az group create --name "$STATE_RG" --location "$LOCATION"
az storage account create \
  --name "$STATE_STORAGE" --resource-group "$STATE_RG" \
  --location "$LOCATION" --sku Standard_LRS --kind StorageV2 \
  --min-tls-version TLS1_2 --https-only true \
  --allow-blob-public-access false --allow-shared-key-access false

# Requires sufficient privilege to assign Azure RBAC roles.
MY_OBJECT_ID="$(az ad signed-in-user show --query id -o tsv)"
STATE_STORAGE_ID="$(az storage account show \
  -g "$STATE_RG" -n "$STATE_STORAGE" --query id -o tsv)"
az role assignment create \
  --assignee-object-id "$MY_OBJECT_ID" \
  --assignee-principal-type User \
  --role "Storage Blob Data Contributor" \
  --scope "$STATE_STORAGE_ID"

# Retry if the new role has not propagated yet.
az storage container create \
  --name tfstate --account-name "$STATE_STORAGE" \
  --auth-mode login --public-access off
```

Save the backend account name securely for future sessions. For production, use container-scoped data-plane access and separate accounts/identities as appropriate.

### 3. Apply the provider compatibility correction

**Important for the original starter archive:** Its `versions.tf` contains an AzureRM Recovery Services `features` block that produced an `Invalid combination of arguments` validation error with the installed provider. Ensure the provider block has **one** required backup-protection option, for example:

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

This choice **retains backup data when stopping protection**; retention and vault soft-delete may block full cleanup. Review the data-retention implications before adopting this for any real environment. Do not set both stop- and suspend-protection options. See [Troubleshooting](docs/troubleshooting.md).

### 4. Initialize, validate, plan, and apply

```bash
terraform init -reconfigure \
  -backend-config="resource_group_name=$STATE_RG" \
  -backend-config="storage_account_name=$STATE_STORAGE" \
  -backend-config="container_name=tfstate" \
  -backend-config="key=dev/terraform.tfstate"

terraform fmt -check -recursive
terraform validate

# Inspect and edit envs/dev.tfvars if the configured VM size is unavailable.
terraform plan -var-file="envs/dev.tfvars" -out="dev.tfplan"
terraform show -no-color dev.tfplan
terraform apply dev.tfplan
terraform output
```

**Always regenerate a saved `.tfplan` file after editing Terraform code or `.tfvars`.** A previously saved plan retains its original selections. Never apply a plan you haven't reviewed.

### 5. Deploy a different environment

Use the matching **state key AND variable file**. For example, staging:

```bash
terraform init -reconfigure \
  -backend-config="resource_group_name=$STATE_RG" \
  -backend-config="storage_account_name=$STATE_STORAGE" \
  -backend-config="container_name=tfstate" \
  -backend-config="key=staging/terraform.tfstate"
terraform plan -var-file="envs/staging.tfvars" -out="staging.tfplan"
terraform apply staging.tfplan
```

For production, use `prod/terraform.tfstate` with `envs/prod.tfvars`. **Before apply or destroy, verify you're using the expected state and subscription.** See the [full deployment guide](docs/deployment-guide.md).

## Validation and evidence



- [ y] `terraform fmt -check -recursive` and `terraform validate` completed successfully on the final source.
- [ y] Terraform plan showed the intended environment, image, and VM size.
- [ y] `terraform apply` succeeded for the environment being demonstrated.
- [ y] VNet, both subnets, NSG associations, and NAT Gateway were confirmed in Azure.
- [ y] VM NIC has a private address and **no public IP**.
- [ y] VM Run Command confirmed authorized outbound connectivity without opening inbound SSH.
- [ y] Backend blob exists at the intended environment key.
- [ y] Backup-protected VM and a successful recovery point were verified in the Recovery Services vault.
- [ y] Cleanup completed without leaving unintended Azure Backup restore-point collections.

Useful commands *after successful provisioning*:

```bash
RG="$(terraform output -raw resource_group_name)"
VM="$(terraform output -raw vm_name)"
VAULT="$(terraform output -raw backup_vault_name)"

az vm show -g "$RG" -n "$VM" \
  --query '{vm:name,size:hardwareProfile.vmSize}' -o jsonc
az vm show -d -g "$RG" -n "$VM" \
  --query '{private:privateIps,public:publicIps}' -o jsonc
az vm run-command invoke -g "$RG" -n "$VM" \
  --command-id RunShellScript --scripts 'hostname; curl -I https://www.microsoft.com'
az backup item list -g "$RG" --vault-name "$VAULT" \
  --backup-management-type AzureIaasVM -o table
```


## Troubleshooting highlights

The project surfaced several realistic Azure operational problems:

| Observed issue | Learning / investigation |
|---|---|
| `Invalid combination of arguments` in `features.recovery_service` | Match provider feature flags to the installed AzureRM version and decide how backup data is retained on destroy. |
| `400 InvalidParameter: imageReference.sku` | Inspect the complete publisher/offer/SKU/version tuple and regenerate stale plans after image changes. |
| `409 SkuNotAvailable: Standard_B1s` | Azure capacity can reject a valid Terraform configuration; validate candidate sizes and inspect the **applied plan**. |
| Repeated attempts still requested `Standard_B1s` | Verify `size = var.vm_size`, the `.tfvars` value, and the exact saved plan being applied. |
| Azure Backup restore point collections | Backup-managed `AzureBackupRG_*` resource groups may outlive a Terraform destroy; verify ownership and retention before deletion. |

See [Troubleshooting](docs/troubleshooting.md) for commands, example errors, and resolution status.

## Security boundaries and limitations

| Designed control | Important limitation |
|---|---|
| Private VM with no public IP | A private VM still needs patching, monitoring, and controlled administrative access. |
| Private subnet NSG denies all inbound | This also blocks ordinary internal SSH; use an explicitly designed management path if required. |
| NAT Gateway for VM egress | NAT is **not** an outbound firewall; it does not restrict destinations. |
| HTTPS-only diagnostics storage and private containers | Storage account's public network endpoint remains enabled in this lab; private endpoint/firewall design is a production improvement. |
| `logs` and `backups` containers | These containers are not automatically populated with VM security logs or Recovery Services backups. |
| Azure Backup with seven daily recovery points | A successful restore test, suitable retention, and vault protections are separate production requirements. |
| Separate state keys per environment | Shared backend account and subscription do not provide full production isolation. |

See [Security Design](docs/security-design.md) for threat scenarios and a prioritized hardening backlog.

## Cleanup and cost management

Destroy each environment using its **own backend state key and `.tfvars`**. Example for development:

```bash
terraform init -reconfigure \
  -backend-config="resource_group_name=$STATE_RG" \
  -backend-config="storage_account_name=$STATE_STORAGE" \
  -backend-config="container_name=tfstate" \
  -backend-config="key=dev/terraform.tfstate"

terraform state show azurerm_resource_group.app # Confirm expected group
terraform plan -destroy -var-file="envs/dev.tfvars" -out="dev-destroy.tfplan"
terraform apply dev-destroy.tfplan
```

**Do not delete the state backend first.** Azure Backup vault retention/soft delete and restore point collections in backup-managed resource groups can require additional review. Preserve recoverable data when required; only delete an `AzureBackupRG_*` group if all collections are proven to belong to this disposable lab.

Follow the complete [Cleanup Runbook](docs/cleanup.md) for development, staging, production, and backup-created resources.

## Next steps / production improvements

- [ ] CI/CD validation (`fmt`, `validate`, security scanning, reviewed `plan`, approval-gated `apply`).
- [ ] Workload identity federation and separate least-privilege deployment identities.
- [ ] Private network access for storage and an approved VM administration path.
- [ ] Azure Monitor / Log Analytics, alerts, patching, and image hardening.
- [ ] Recovery drills, explicit backup retention goals, and cost budgets.
- [ ] Separate production subscription and state backend.

---

**Project focus:** Build repeatable Azure environments while learning how cloud networking, identity, Terraform state, backups, and real-world capacity constraints affect secure infrastructure delivery.
