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

    # AWS S3와 서로 동기화하는 컨테이너
    sync_container = local.storage.sync_container
  }
}

output "backend_identity" {
  value = {
    client_id = azurerm_user_assigned_identity.backend.client_id # ServiceAccount annotation azure.workload.identity/client-id
  }
}

# AWS Lambda가 Entra 토큰으로 바꿀 때 쓰는 값(비밀 아님). 기능이 꺼져 있으면 null
#   AZURE_TENANT_ID = tenant_id, 토큰 audience = audience
#   identities: 대상(key_vault · storage)별 AZURE_CLIENT_ID = client_id, subjects = 등록된 Lambda 역할 ARN
output "aws_identity" {
  value = local.aws_identity.enabled ? {
    tenant_id = local.tenant_id
    audience  = local.aws_identity.audience

    identities = {
      for k, v in azurerm_user_assigned_identity.aws : k => {
        client_id    = v.client_id
        principal_id = v.principal_id
        subjects     = local.aws_identity_target[k].role_arns
      }
    }
  } : null
}

# 복제 경보. 기능이 꺼져 있으면 null
output "mysql_alert" {
  value = local.mysql_alert.enabled ? {
    action_group_id = azurerm_monitor_action_group.mysql[0].id
    alert_ids       = { for k, v in azurerm_monitor_metric_alert.mysql : k => v.id }
  } : null
}
