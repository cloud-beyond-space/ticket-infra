# HTTPS 인증서 전용 Key Vault. App Gateway(core)가 관리 ID로 여기 있는 인증서를 읽는다
# 보안 검사 예외: 네트워크 제한이 없다. 갱신 워크플로와 Application Gateway가 공개 주소로 접근하고, RBAC 역할로 통제한다
#   인증서의 개인 키가 들어 있다. core를 띄운 뒤 Application Gateway가 읽는지 확인하면서 기본 차단으로 바꾼다
#trivy:ignore:AZU-0013
resource "azurerm_key_vault" "cert" {
  name                = local.key_vault_cert.name
  resource_group_name = local.key_vault_cert.resource_group_name
  location            = local.location
  tenant_id           = data.azurerm_client_config.current.tenant_id

  sku_name                   = local.key_vault_cert.sku_name
  rbac_authorization_enabled = true

  soft_delete_retention_days = local.key_vault_cert.soft_delete_retention_days
  purge_protection_enabled   = local.key_vault_cert.purge_protection_enabled

  # 방화벽 없이 네트워크는 열어 두고 접근은 RBAC으로만 통제한다. 앱 비밀은 여기에 두지 않는다
  # 인증서를 올리는 terraform(main-tls.tf)과 읽는 Application Gateway가 공용 경로로 접근한다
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

  # 대상은 처음 apply한 사람으로 고정한다. 워크플로가 apply할 때 대상을 워크플로의 관리 ID로 바꾸려 하지 않게 한다
  lifecycle {
    ignore_changes = [principal_id]
  }
}

# 포털 · CLI에서 실수로 지우는 것을 막는다(terraform 밖의 삭제). 볼트 안의 인증서 · 비밀을 넣고 바꾸는 것은 막지 않는다
resource "azurerm_management_lock" "key_vault_cert" {
  name       = "do-not-delete"
  scope      = azurerm_key_vault.cert.id
  lock_level = "CanNotDelete"
  notes      = "HTTPS 인증서 볼트. core(환경)를 지워도 남긴다"
}
