# core에서 Private Endpoint · 쓰기 권한을 붙일 때 쓰는 값
output "data" {
  value = {
    storage_account_id   = azurerm_storage_account.data.id
    storage_account_name = azurerm_storage_account.data.name
    container_name       = azurerm_storage_container.data.name
    blob_endpoint        = azurerm_storage_account.data.primary_blob_endpoint
  }
}
