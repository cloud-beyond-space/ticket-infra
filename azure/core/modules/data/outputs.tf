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
    id       = azurerm_mysql_flexible_server.this.id
    name     = azurerm_mysql_flexible_server.this.name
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

# 복제 경보. 기능이 꺼져 있으면 null
output "mysql_alert" {
  value = local.mysql_alert.enabled ? {
    action_group_id = azurerm_monitor_action_group.mysql[0].id
    alert_ids       = { for k, v in azurerm_monitor_metric_alert.mysql : k => v.id }
  } : null
}

# 주간 덤프. 기능이 꺼져 있으면 null
output "mysql_longterm_data" {
  value = local.mysql_longterm_data.enabled ? {
    client_id       = azurerm_user_assigned_identity.mysql_longterm_data[0].client_id # ServiceAccount annotation azure.workload.identity/client-id
    service_account = local.mysql_longterm_data.service_account
    container       = local.mysql_longterm_data.container
  } : null
}
