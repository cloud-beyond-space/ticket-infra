# k8s ConfigMap · SecretProviderClass 에 넣을 값 (비밀은 포함하지 않는다)
output "key_vault" {
  value = {
    id      = azurerm_key_vault.this.id
    name    = azurerm_key_vault.this.name
    uri     = azurerm_key_vault.this.vault_uri
    secrets = concat(keys(local.password), ["redis-password"])
  }
}

output "mysql" {
  value = {
    host     = azurerm_mysql_flexible_server.this.fqdn # DB_HOST
    database = local.mysql.database                    # DB_NAME
    admin    = local.mysql.administrator_login
  }
}

output "redis" {
  value = {
    host = azurerm_managed_redis.this.hostname                 # REDIS_HOST
    port = azurerm_managed_redis.this.default_database[0].port # REDIS_PORT (10000)
    ssl  = true                                                # REDIS_SSL
  }
}

output "storage" {
  value = {
    id            = azurerm_storage_account.this.id
    name          = azurerm_storage_account.this.name
    blob_endpoint = azurerm_storage_account.this.primary_blob_endpoint
    containers    = local.storage.containers
  }
}

output "backend_identity" {
  value = {
    client_id = azurerm_user_assigned_identity.backend.client_id # ServiceAccount annotation azure.workload.identity/client-id
  }
}
