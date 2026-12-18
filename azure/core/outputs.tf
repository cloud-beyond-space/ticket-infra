output "resource_group" {
  value = {
    name = azurerm_resource_group.this.name
  }
}

output "network" {
  value = module.network
}

output "edge" {
  value = module.edge
}

output "platform_aks" {
  value = module.platform.aks
}

# k8s ConfigMap에 넣을 값: DB_HOST · REDIS_HOST · REDIS_PORT · Key Vault 이름 · backend 워크로드 ID
output "data" {
  value = {
    key_vault        = module.data.key_vault
    mysql            = module.data.mysql
    redis            = module.data.redis
    storage          = module.data.storage
    backend_identity = module.data.backend_identity
  }
}

output "integration" {
  value = module.integration
}
