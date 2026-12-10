resource "random_string" "storage_suffix" {
  length  = 6
  upper   = false
  lower   = false
  numeric = true
  special = false
}

resource "azurerm_storage_account" "diagnostics" {
  name                            = "st${var.project}${var.environment}${random_string.storage_suffix.result}"
  resource_group_name             = azurerm_resource_group.app.name
  location                        = azurerm_resource_group.app.location
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  account_kind                    = "StorageV2"
  https_traffic_only_enabled      = true
  min_tls_version                 = "TLS1_2"
  allow_nested_items_to_be_public = false
  default_to_oauth_authentication = true

  # Custom VM boot diagnostics needs platform access to this storage endpoint.
  # For production, plan private endpoint and firewall/network policies separately.
  public_network_access_enabled = true

  blob_properties {
    delete_retention_policy {
      days = 7
    }
    container_delete_retention_policy {
      days = 7
    }
  }

  tags = local.common_tags
}

# These containers are private by default. VM boot diagnostics creates its
# own boot-log blobs; it does not write into the "logs" container below.
resource "azurerm_storage_container" "logs" {
  name                  = "logs"
  storage_account_id    = azurerm_storage_account.diagnostics.id
  container_access_type = "private"
}

resource "azurerm_storage_container" "backups" {
  name                  = "backups"
  storage_account_id    = azurerm_storage_account.diagnostics.id
  container_access_type = "private"
}

# Allow the interactive deployer to upload a test file using Azure CLI login.
data "azurerm_client_config" "current" {}

resource "azurerm_role_assignment" "deployer_blob_data" {
  scope                = azurerm_storage_account.diagnostics.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = data.azurerm_client_config.current.object_id
}
