resource "azurerm_key_vault" "this" {
  name                = local.key_vault.name
  resource_group_name = local.resource_group_name
  location            = local.location
  tenant_id           = local.tenant_id

  sku_name                   = local.key_vault.sku_name
  rbac_authorization_enabled = true

  soft_delete_retention_days = local.key_vault.soft_delete_retention_days
  purge_protection_enabled   = local.key_vault.purge_protection_enabled

  # 클러스터는 Private Endpoint로 접근한다. 공용 접근은 terraform 실행 IP만 허용한다
  public_network_access_enabled = true

  network_acls {
    default_action = "Deny"
    bypass         = "AzureServices"
    ip_rules       = local.key_vault.allowed_ips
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

resource "azurerm_key_vault_secret" "password" {
  for_each = local.password

  name         = each.key
  value        = random_password.this[each.key].result
  key_vault_id = azurerm_key_vault.this.id

  depends_on = [azurerm_role_assignment.key_vault_admin]
}

resource "azurerm_key_vault_secret" "redis_password" {
  name         = "redis-password"
  value        = azurerm_managed_redis.this.default_database[0].primary_access_key
  key_vault_id = azurerm_key_vault.this.id

  depends_on = [azurerm_role_assignment.key_vault_admin]
}
