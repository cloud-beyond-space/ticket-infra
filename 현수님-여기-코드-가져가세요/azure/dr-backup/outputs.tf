output "account_name" {
  value = azurerm_storage_account.this.name
}

output "container" {
  value = azurerm_storage_container.dumps.name
}

output "blob_endpoint" {
  value = azurerm_storage_account.this.primary_blob_endpoint
}

# dr/backup/backup.sh 가 쿠버네티스 ConfigMap 에 넣는다(비밀 아님)
output "dump_identity" {
  value = {
    client_id = azurerm_user_assigned_identity.dump.client_id
    tenant_id = data.azurerm_client_config.current.tenant_id
  }
}
