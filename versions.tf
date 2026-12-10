terraform {
  required_version = ">= 1.6.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.0"
    }
  }

  # Account, container, and environment-specific blob key are set during init.
  backend "azurerm" {
    use_azuread_auth = true
    use_cli          = true
  }
}

provider "azurerm" {
  subscription_id = var.subscription_id

  features {
    recovery_service {

      # Allow Terraform to remove VM backup protection
      # and delete backup data during lab cleanup
      vm_backup_stop_protection_and_retain_data_on_destroy = false

      # Attempt to purge protected items when
      # the Recovery Services vault is destroyed
      purge_protected_items_from_vault_on_destroy = true
    }
  }
}

