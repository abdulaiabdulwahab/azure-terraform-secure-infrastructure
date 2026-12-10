output "resource_group_name" {
  value = azurerm_resource_group.app.name
}

output "vm_name" {
  value = azurerm_linux_virtual_machine.private_vm.name
}

output "vm_private_ip" {
  value = azurerm_network_interface.private_vm.private_ip_address
}

output "vm_public_ip_assigned" {
  value = false
}

output "nat_public_ip" {
  value = azurerm_public_ip.nat.ip_address
}

output "storage_account_name" {
  value = azurerm_storage_account.diagnostics.name
}

output "storage_account_id" {
  value = azurerm_storage_account.diagnostics.id
}

output "backup_vault_name" {
  value = azurerm_recovery_services_vault.main.name
}

output "vnet_name" {
  value = azurerm_virtual_network.main.name
}
