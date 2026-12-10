# Security Design and Threat Model

> **Status:** Controls described below are implemented **in Terraform configuration** unless marked as planned. Deployment and effective-state verification must be documented separately. This is a portfolio lab, not an audited compliance claim.

## 1. Security objectives

The design aims to reduce exposed attack surface, make infrastructure configuration reviewable, protect Terraform state, limit unnecessary inbound network access, and maintain recovery capability for the VM.

### Trust boundaries

1. **Engineer/deployment identity → Azure management plane:** authenticated Azure CLI / RBAC.
2. **Terraform process → state backend:** Entra-authenticated Blob access; state is sensitive even if no plain-text passwords are configured.
3. **Internet → application network:** private VM has no public IP and private subnet denies inbound traffic.
4. **VM → internet:** NAT Gateway supports outbound connectivity; outgoing traffic is **not** restricted to a destination allowlist by the supplied code.
5. **Application workload → storage/backup:** diagnostic storage and Azure Backup have different protection, network, and retention models.

## 2. Implemented controls and limitations

| Control | Configuration in project | What it protects / limitation |
|---|---|---|
| Private VM placement | NIC attached to `snet-private` without `public_ip_address_id` | Eliminates a direct public VM IP; other network paths still require assessment |
| Explicit inbound deny | `nsg-private-*` priority `4096` rule | Blocks inbound traffic to the private subnet, including VNet-originated inbound traffic; no ordinary SSH path exists |
| Public tier | `nsg-public-*` allows Internet TCP 443; denies other inbound | Intended for a future edge workload; no such workload is deployed; unused allow rule could be removed for stricter default posture |
| SSH key authentication | `disable_password_authentication = true`; ED25519 public key supplied | Avoids password-based SSH login; protect the private key outside Git |
| Managed identity | System-assigned VM identity | Identity exists but **no application permissions are granted** in this sample |
| Outbound NAT | NAT Gateway associated with private subnet | Allows internet egress without assigning an inbound public VM IP; not a web/content firewall |
| Storage transport | HTTPS-only and TLS minimum 1.2 | Protects transport; does not by itself make the storage account private |
| Anonymous blob protection | `allow_nested_items_to_be_public = false`; containers `private` | Prevents anonymous blob/container access; authorized identities can still read if granted roles |
| Diagnostics storage reachability | `public_network_access_enabled = true` | Network endpoint remains publicly reachable for this lab; production should use a reviewed boot-diagnostics and networking design |
| Deployer access to blobs | `Storage Blob Data Contributor` at diagnostics account scope | Necessary for the documented manual upload test, but broad for production; use separate test identity or narrower scope |
| State authentication | `backend "azurerm"` using Entra ID + Azure CLI | Avoids embedding storage account keys in Terraform source; state permissions are still critical |
| VM backup | Recovery Services vault, daily policy, `azurerm_backup_protected_vm` | Enables VM recovery *when deployment/protection succeeds*. Seven-day daily retention is an illustrative lab policy, not a production RPO/RTO guarantee |
| Resource tagging | Project, Environment, ManagedBy tags | Supports inventory and cost tracking; tags are not an access-control boundary |

## 3. Threat scenarios

| Threat | Mitigation in lab | Residual risk / recommended improvement |
|---|---|---|
| Automated SSH scanning from internet | No public IP on VM; inbound deny | Manage VM through approved private admin path; monitor sign-ins and endpoint configuration |
| Infrastructure drift | Terraform source + remote state | Introduce CI/CD plan review, policy-as-code and drift detection |
| Credential leakage | SSH private key stays local; no secrets in Git; CLI identity for backend | State may still contain sensitive metadata; enable secret scanning, least-privilege identities and state encryption/access controls |
| Unauthorized access to stored blobs | Non-public containers; Entra data roles | Reduce data-plane role scope, add storage network access controls/private endpoints and logging |
| Compromised VM using outbound connectivity | NAT enables egress but no inbound exposure | Restrict outbound destinations, apply patch/hardening controls, enable Defender and log collection |
| Accidental VM deletion/corruption | Recovery Services vault and policy | Demonstrate a real restore; define appropriate retention, immutability, vault protections, and tested recovery runbooks |
| Accidental teardown | Separate state keys by environment | Production should have separate accounts/identities and manual deletion approval |
| Backup artifacts survive after Terraform destroy | Azure Backup soft delete and instant-recovery collections | Follow lifecycle-aware backup cleanup; never purge protected data reflexively |

## 4. Secure deployment practices

- Authenticate using `az login` and select the intended subscription explicitly.
- Supply subscription ID through `ARM_SUBSCRIPTION_ID` and `TF_VAR_subscription_id`.
- Store each environment's state in its own blob key and check the state resource group before destructive changes.
- Review `terraform plan` before `terraform apply`; regenerate the plan after any `.tf` or `.tfvars` change.
- Do not commit `.terraform/`, `*.tfstate`, `*.tfplan`, private SSH keys, account credentials, or terminal transcripts containing tokens.
- Commit `.terraform.lock.hcl` once generated to record provider selections; review changes when upgrading providers.
- Validate RBAC separately for the backend account and application diagnostics account.
- Treat Azure Backup restore points as data requiring explicit preservation/deletion decisions, especially in production.

## 5. Production hardening backlog

**Identity and access:** Separate deployment identity per environment using workload identity federation; use scoped RBAC and approval gates; review managed-identity permissions; use Privileged Identity Management where appropriate.

**Networking:** Private endpoint/network restrictions for storage; private administrator access via VPN/Bastion and deliberately narrow NSG rules; egress filtering; explicit deny rules where justified; DNS/private zone integration.

**Compute:** Proven hardened image, disk encryption strategy, patch orchestration, Defender for Cloud, endpoint monitoring, vulnerability assessment, and SSH key rotation.

**Operations and resilience:** Log Analytics, diagnostic settings, alerts, recovery test/restore drills, backup policy/RPO/RTO review, backup immutability and secure vault settings, cost budgets, CI/CD validation and security scanning.

**Environment separation:** Separate production state backend, identity and ideally subscription; automated teardown only for disposable environments.

## 6. Security evidence for recruiters

Use redacted screenshots or command output to prove each control, e.g. a VM NIC with `publicIpAddress` absent, subnet-to-NSG association, state blob path, and a completed backup job. Never label a planned security control as independently verified.

See [Architecture](architecture.md), [Deployment Guide](deployment-guide.md), and [Troubleshooting](troubleshooting.md).

## References

- [Terraform AzureRM backend authentication](https://developer.hashicorp.com/terraform/language/backend/azurerm)
- [Azure Backup vault deletion and protection dependencies](https://learn.microsoft.com/en-us/azure/backup/backup-azure-delete-vault)
- [Azure Backup soft delete](https://learn.microsoft.com/en-us/azure/backup/backup-azure-enhanced-soft-delete-configure-manage)
