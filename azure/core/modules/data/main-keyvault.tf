resource "azurerm_key_vault" "this" {
  name                = local.key_vault.name
  resource_group_name = local.resource_group_name
  location            = local.location
  tenant_id           = local.tenant_id

  sku_name                   = local.key_vault.sku_name
  rbac_authorization_enabled = true

  soft_delete_retention_days = local.key_vault.soft_delete_retention_days
  purge_protection_enabled   = local.key_vault.purge_protection_enabled

  # 클러스터는 Private Endpoint로 접근한다. terraform 은 비밀을 관리 API로 넣어서 방화벽을 지나지 않는다
  # 허용 IP는 PC에서 비밀을 읽는 스크립트(scripts/keyvault-access-lib.sh 의 kv_secret)가 넣었다 뺀다. terraform 은 목록을 건드리지 않는다
  public_network_access_enabled = true

  network_acls {
    default_action = "Deny"
    bypass         = "AzureServices"
  }

  lifecycle {
    ignore_changes = [network_acls[0].ip_rules]
  }

  tags = merge(local.tags, {
    Name = local.key_vault.name
  })
}

resource "azurerm_role_assignment" "key_vault_admin" {
  for_each = toset(var.admin_object_ids)

  scope                = azurerm_key_vault.this.id
  role_definition_name = local.key_vault.admin_role
  principal_id         = each.value
}

resource "random_password" "this" {
  for_each = local.password

  length  = each.value
  special = false
}

# 비밀은 관리 API(management.azure.com)로 넣는다
#   데이터 API(*.vault.azure.net)는 Key Vault 방화벽의 허용 IP만 받아서, terraform을 돌리는 곳(다른 장소 · GitHub 러너)마다 IP를 넣어야 했다
#   관리 API는 방화벽을 거치지 않고, 필요한 권한은 Microsoft.KeyVault/vaults/secrets/write(Contributor에 포함)다
#   - 넣기만 한다. 값을 다시 읽지 않으므로 밖에서 값이 바뀌어도 terraform은 모른다
#   - 관리 API는 비밀 삭제를 지원하지 않는다(DeleteNotSupported). 그래서 삭제 단계가 없는 azapi_resource_action 을 쓴다
#     이름을 바꾸거나 여기서 빼면 옛 비밀이 Key Vault에 남는다. Key Vault를 지우면 같이 없어진다
#   - sensitive_body 는 plan 출력과 state에 값을 남기지 않는다(해시만 둔다). 값이 바뀌면 다시 넣는다
resource "azapi_resource_action" "password" {
  for_each = local.password

  type        = "Microsoft.KeyVault/vaults/secrets@2023-07-01"
  resource_id = "${azurerm_key_vault.this.id}/secrets/${each.key}"
  method      = "PUT"

  sensitive_body = {
    properties = {
      value = random_password.this[each.key].result
    }
  }
}

resource "azapi_resource_action" "redis_password" {
  type        = "Microsoft.KeyVault/vaults/secrets@2023-07-01"
  resource_id = "${azurerm_key_vault.this.id}/secrets/redis-password"
  method      = "PUT"

  sensitive_body = {
    properties = {
      value = azurerm_managed_redis.this.default_database[0].primary_access_key
    }
  }
}
