# HTTPS 인증서 전용 Key Vault. App Gateway(core)가 관리 ID로 여기 있는 인증서를 읽는다
resource "azurerm_key_vault" "cert" {
  name                = local.key_vault_cert.name
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  tenant_id           = data.azurerm_client_config.current.tenant_id

  sku_name                   = local.key_vault_cert.sku_name
  rbac_authorization_enabled = true

  soft_delete_retention_days = local.key_vault_cert.soft_delete_retention_days
  purge_protection_enabled   = local.key_vault_cert.purge_protection_enabled

  # 인증서 발급 서비스(App Service Certificate)는 Key Vault 방화벽의 신뢰할 수 있는 서비스가 아니므로
  # 네트워크는 열어 두고 접근은 RBAC으로만 통제한다. 앱 비밀은 여기에 두지 않는다
  public_network_access_enabled = true

  tags = merge(local.tags, {
    Name = local.key_vault_cert.name
  })

  lifecycle {
    prevent_destroy = true
  }
}

resource "azurerm_role_assignment" "key_vault_cert_admin" {
  scope                = azurerm_key_vault.cert.id
  role_definition_name = local.key_vault_cert.admin_role
  principal_id         = data.azurerm_client_config.current.object_id
}

# 포털 · CLI에서 실수로 지우는 것을 막는다(terraform 밖의 삭제). 볼트 안의 인증서 · 비밀을 넣고 바꾸는 것은 막지 않는다
# App Service Certificate를 쓰면 Azure가 이 볼트에 잠금(AppServiceCertificateLock)을 하나 더 건다
resource "azurerm_management_lock" "key_vault_cert" {
  name       = "do-not-delete"
  scope      = azurerm_key_vault.cert.id
  lock_level = "CanNotDelete"
  notes      = "HTTPS 인증서 볼트. core(환경)를 지워도 남긴다"
}
