variable "subscription_id" {
  description = "Azure subscription ID, supplied through TF_VAR_subscription_id."
  type        = string
}

variable "project" {
  description = "Short lowercase identifier (max 9 characters) used in resource names."
  type        = string
  default     = "iaclab"

  validation {
    condition     = can(regex("^[a-z0-9]{1,9}$", var.project))
    error_message = "project must contain 1-9 lowercase letters or digits."
  }
}

variable "environment" {
  description = "Target environment."
  type        = string

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "environment must be dev, staging, or prod."
  }
}

variable "location" {
  description = "Azure region."
  type        = string
  default     = "canadacentral"
}

variable "vnet_cidr" {
  description = "Address range of the VNet."
  type        = string
}

variable "public_subnet_cidr" {
  description = "Public-tier subnet range; no public server is deployed here."
  type        = string
}

variable "private_subnet_cidr" {
  description = "Private-tier subnet range for the VM."
  type        = string
}

variable "vm_size" {
  description = "Azure VM SKU; may vary by region and available quota."
  type        = string
  default     = "Standard_D2s_v3"
}

variable "admin_username" {
  description = "Local administrator account on the Linux VM."
  type        = string
  default     = "azureadmin"
}

variable "ssh_public_key_path" {
  description = "Public key on your local machine (never use a private-key path)."
  type        = string
  default     = "~/.ssh/azure-iac-lab.pub"
}
