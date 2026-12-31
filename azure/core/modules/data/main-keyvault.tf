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

  # ip_rules 는 만들 때만 적용된다(아래 ignore_changes). 이미 있는 Key Vault 의 목록은 바뀌지 않는다
  #   NAT 게이트웨이 공인 IP 를 미리 넣는 이유: VNet 안의 DR 실행 VM 이 dr/ 스크립트의 kv_secret 으로 비밀을 읽는다
  #   kv_secret 은 자기 공인 IP(= 이 NAT IP)가 목록에 없으면 넣으려 하는데, VM 의 관리 ID 에는 목록을 바꾸는 권한을 주지 않았다
  #   실제 통신은 Private Endpoint 로 간다. 목록에 있으면 kv_secret 이 목록을 건드리지 않고 지나간다
  network_acls {
    default_action = "Deny"
    bypass         = "AzureServices"
    ip_rules       = [var.key_vault_nat_ip]
  }

  lifecycle {
    ignore_changes = [network_acls[0].ip_rules]
  }

  tags = merge(local.tags, {
    Name = local.key_vault.name
  })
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
