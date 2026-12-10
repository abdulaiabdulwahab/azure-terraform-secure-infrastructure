# Architecture — Secure Azure Infrastructure with Terraform

> **Project type:** Infrastructure as Code (IaC) portfolio lab  
> **Primary stack:** Terraform (AzureRM 4.x), Microsoft Azure, Ubuntu Linux, Azure CLI  
> **Scope:** Parameterized development, staging, and production *configurations*. Do not interpret the presence of three variable files as evidence that all three environments were successfully deployed.

## 1. Business problem and objective

A small organization needs consistent, defensible cloud infrastructure across development, staging, and production. Manually configuring each environment in the Azure Portal risks configuration drift, inconsistent network rules, and difficult cleanup.

This solution expresses Azure resources as reusable Terraform configuration, segregates the application VM from direct public access, uses a dedicated Azure Blob backend for state, and defines VM backup protection. It is a **learning/reference architecture**, not a fully production-hardened landing zone.

## 2. Architecture diagram

GitHub renders this Mermaid diagram directly in Markdown.

```mermaid
flowchart TB
    Engineer[Engineer / Git Bash / Terraform CLI]
    Engineer -->|az login + terraform init/plan/apply| ARM[Azure Resource Manager]
    Engineer <-->|Entra-authenticated state read/write + lock| Backend[(Dedicated Terraform state storage\nrg-iaclab-tfstate / tfstate container)]

    subgraph AppRG[Per-environment resource group: rg-iaclab-ENV]
        subgraph VNet[Azure VNet: 10.x.0.0/16]
            Public[Public-tier subnet: 10.x.1.0/24\nNSG: HTTPS inbound rule, otherwise deny\nNo public workload provisioned]
            Private[Private subnet: 10.x.2.0/24\nNSG: deny all inbound]
            VM[Ubuntu VM + private NIC\nSSH public-key auth, no public IP]
            Private --> VM
        end
        NAT[NAT Gateway + static public egress IP]
        Private -->|outbound path| NAT
        Storage[(Storage account\nVM boot diagnostics + private logs/backups containers)]
        Vault[Recovery Services vault\nDaily VM backup policy]
        Vault -->|protects| VM
        VM -.->|boot diagnostics| Storage
    end
    ARM --> AppRG
    NAT -->|outbound only| Internet((Internet))
    Vault -.->|may create Azure Backup instant-recovery snapshots| SnapshotRG[AzureBackupRG_*\nAzure-managed restore point collections]
```

**Terminology:** The "public" subnet is a *designated tier*, not proof of public reachability; the supplied Terraform provisions no internet-facing VM or load balancer there. The NAT public IP is used for egress, not attached to the private VM.

## 3. Resource inventory

| Terraform file | Resources / responsibility | Key design decision |
|---|---|---|
| `versions.tf` | Terraform/provider requirements and Azure Blob backend | Azure CLI + Microsoft Entra authentication for state |
| `network.tf` | Resource group, VNet, two subnets, NSGs and associations, NAT Gateway and egress public IP | Private VM subnet has an explicit inbound deny rule |
| `compute.tf` | NIC and Ubuntu Linux VM | No public NIC IP; SSH-key auth; system-assigned identity |
| `storage.tf` | Diagnostics storage account; `logs`, `backups` containers; deployer blob role assignment | Containers are private; storage HTTPS-only; service endpoint is still public |
| `backup.tf` | Recovery Services vault, VM backup policy and VM protection association | VM backup uses the vault, **not** the `backups` blob container |
| `outputs.tf` | Resource names, IDs and computed private/NAT IPs | Outputs aid verification; they are not automatic evidence of successful tests |
| `envs/*.tfvars` | Environment-specific VM size, location and CIDR values | Same code, different inputs and backend state keys |

The remote-state storage account is bootstrapped separately with Azure CLI because the Terraform backend must exist **before** `terraform init`.

## 4. Environment boundaries

| Setting | Development | Staging | Production |
|---|---|---|---|
| Resource group (intended) | `rg-iaclab-dev` | `rg-iaclab-staging` | `rg-iaclab-prod` |
| VNet CIDR | `10.10.0.0/16` | `10.20.0.0/16` | `10.30.0.0/16` |
| Public subnet | `10.10.1.0/24` | `10.20.1.0/24` | `10.30.1.0/24` |
| Private subnet | `10.10.2.0/24` | `10.20.2.0/24` | `10.30.2.0/24` |
| Azure Blob state key | `dev/terraform.tfstate` | `staging/terraform.tfstate` | `prod/terraform.tfstate` |
| Region in provided examples | Canada Central | Canada Central | Canada Central |

The `.tfvars` examples initially specify `Standard_B1s`, which encountered capacity restrictions in Canada Central during this lab. Select and verify a VM size available to your subscription and location before deployment.

**Important isolation limitation:** Separate state blobs and resource groups are useful for learning but are not complete production isolation. The provided setup uses a common subscription and state storage account. Real production environments should consider separate deployment identities, state accounts, RBAC boundaries, subscriptions, and change approvals.

## 5. Network and identity flows

1. **Management plane:** Terraform calls Azure Resource Manager using an authenticated Azure CLI identity.
2. **State plane:** The Azure Blob backend authenticates using Microsoft Entra ID. Terraform state supports persistence and locking. Do not publish or share state files.
3. **Inbound traffic:** The private subnet's NSG explicitly denies inbound traffic. There is **no public IP on the VM**. Conventional SSH from the public internet is not available.
4. **Outbound traffic:** The private subnet is associated with a NAT Gateway using a dedicated static public IP. Outbound NSG defaults still apply and should be reviewed for production least privilege.
5. **Diagnostics:** The VM's custom boot-diagnostics storage account captures boot information; the user-created `logs` container is *not* automatically populated.
6. **Backups:** A Recovery Services vault applies a daily policy to the VM; Azure Backup may create instant recovery restore-point collections in a separate `AzureBackupRG_*` resource group.

For management-plane inspection of the private VM without opening inbound SSH, use Azure VM Run Command where available. For interactive production administration, design an approved private connectivity path (for example, Azure Bastion or VPN) with explicit NSG rules.

## 6. Verification evidence to capture

Only check boxes after observing the real result in Azure:

- [ ] `terraform fmt -check -recursive` and `terraform validate` succeeded.
- [ ] Saved plan reviewed and applied to a named environment.
- [ ] Azure VNet contains the correct subnets and associations.
- [ ] Private VM has a private NIC address and **no attached public IP**.
- [ ] Private NSG contains the inbound deny rule.
- [ ] NAT Gateway is associated with the private subnet and the VM can reach an approved outbound endpoint.
- [ ] Terraform state blob exists at the expected **environment-specific key**.
- [ ] Recovery Services vault reports the protected VM and a completed recovery point (if deployment succeeded).
- [ ] Resource and backup cleanup was verified at the end of the lab.

A partial/failed deployment is still a legitimate technical learning result. Distinguish **designed**, **deployed**, and **verified** resources in your portfolio.

## 7. Known limitations and production improvements

- No private endpoints/storage firewall restrictions for the diagnostics storage account.
- No Bastion, VPN, centralized firewall, or approved administrator-access workflow.
- No Azure Monitor alerting, Log Analytics integration, patch-management baseline, or vulnerability reporting in this project.
- Boot diagnostics alone is **not** equivalent to centralized VM application/security log collection.
- The public subnet's HTTPS allow rule has no matching deployed workload.
- Shared state account and subscription are convenient for a lab, not ideal for production separation of duties.
- Recovery retention is short (seven daily recovery points), and restore testing is not automated.
- No CI/CD plan approvals or automated policy/scanning gates yet.

See [Security Design](security-design.md), [Deployment Guide](deployment-guide.md), [Troubleshooting](troubleshooting.md), and [Cleanup](cleanup.md).

## References

- [Terraform AzureRM backend](https://developer.hashicorp.com/terraform/language/backend/azurerm)
- [Azure Backup: manage Azure VM backups](https://learn.microsoft.com/en-us/azure/backup/backup-azure-manage-vms)
- [Azure Backup: restore point collections and backup-managed resource groups](https://learn.microsoft.com/en-us/troubleshoot/azure/virtual-machines/windows/move-resources-backup-error)
