resource "azurerm_storage_account" "this" {
  name                = local.storage.name
  resource_group_name = local.resource_group_name
  location            = local.location

  account_tier             = local.storage.account_tier
  account_replication_type = local.storage.account_replication_type

  min_tls_version                 = "TLS1_2"
  allow_nested_items_to_be_public = false

  # 키 · SAS 대신 Entra ID(관리 ID)로만 접근한다
  shared_access_key_enabled       = false
  default_to_oauth_authentication = true

  # Private Endpoint로만 접근한다
  public_network_access_enabled = false

  # 공용 접근을 실수로 켜도 허용한 곳 말고는 막히게 한다
  network_rules {
    default_action = "Deny"
    bypass         = ["AzureServices"]
  }

  tags = merge(local.tags, {
    Name = local.storage.name
  })
}

# 컨테이너는 ARM API로 만든다(storage_account_id). 공용 접근이 막혀 있어도 생성된다
resource "azurerm_storage_container" "this" {
  for_each = toset(local.storage.containers)

  name                  = each.value
  storage_account_id    = azurerm_storage_account.this.id
  container_access_type = "private"
}
