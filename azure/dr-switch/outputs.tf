output "account_name" {
  value = azurerm_storage_account.this.name
}

output "resource_group_name" {
  value = azurerm_resource_group.this.name
}

# aws/50-edge 의 dr_switch.host 에 넣는다
output "web_host" {
  value = azurerm_storage_account.this.primary_web_host
}

output "switch_url" {
  value = "https://${azurerm_storage_account.this.primary_web_host}/${local.switch.blob_name}"
}
