# MySQL 장기 보관(주간 덤프, 5년). 덤프 작업 Pod가 쓸 네트워크 경로와 권한만 만든다
# Storage 계정은 bootstrap-blob 에 있다. 그 계정 ID를 넣기 전에는 아무것도 만들지 않는다
resource "azurerm_private_endpoint" "mysql_longterm_data" {
  count = local.mysql_longterm_data.enabled ? 1 : 0

  name                = "${local.namespace}-pe-mysql-longterm-data"
  resource_group_name = local.resource_group_name
  location            = local.location
  subnet_id           = var.subnet_id["pe"]

  private_service_connection {
    name                           = "${local.namespace}-psc-mysql-longterm-data"
    private_connection_resource_id = local.mysql_longterm_data.storage_account_id
    subresource_names              = ["blob"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "mysql-longterm-data"
    private_dns_zone_ids = [var.private_dns_zone_id["blob"]]
  }

  tags = local.tags
}

# 덤프 Pod의 워크로드 ID. backend 와 나눠서 앱이 덤프 파일에 접근하지 못하게 한다
resource "azurerm_user_assigned_identity" "mysql_longterm_data" {
  count = local.mysql_longterm_data.enabled ? 1 : 0

  name                = "${local.namespace}-id-mysql-longterm-data"
  resource_group_name = local.resource_group_name
  location            = local.location

  tags = merge(local.tags, {
    Name = "${local.namespace}-id-mysql-longterm-data"
  })
}

resource "azurerm_federated_identity_credential" "mysql_longterm_data" {
  count = local.mysql_longterm_data.enabled ? 1 : 0

  name                      = "aks-${local.mysql_longterm_data.namespace}-${local.mysql_longterm_data.service_account}"
  user_assigned_identity_id = azurerm_user_assigned_identity.mysql_longterm_data[0].id

  audience = ["api://AzureADTokenExchange"]
  issuer   = var.aks_oidc_issuer_url
  subject  = "system:serviceaccount:${local.mysql_longterm_data.namespace}:${local.mysql_longterm_data.service_account}"
}

# 덤프 컨테이너에만 쓴다
resource "azurerm_role_assignment" "mysql_longterm_data_blob" {
  count = local.mysql_longterm_data.enabled ? 1 : 0

  scope                = "${local.mysql_longterm_data.storage_account_id}/blobServices/default/containers/${local.mysql_longterm_data.container}"
  role_definition_name = local.mysql_longterm_data.blob_role
  principal_id         = azurerm_user_assigned_identity.mysql_longterm_data[0].principal_id
  principal_type       = "ServicePrincipal"
}

# Key Vault 전체가 아니라 MySQL 관리자 비밀번호 하나만 읽는다
resource "azurerm_role_assignment" "mysql_longterm_data_secret" {
  count = local.mysql_longterm_data.enabled ? 1 : 0

  scope                = "${azurerm_key_vault.this.id}/secrets/mysql-admin-password"
  role_definition_name = local.mysql_longterm_data.secret_role
  principal_id         = azurerm_user_assigned_identity.mysql_longterm_data[0].principal_id
  principal_type       = "ServicePrincipal"

  # 범위가 비밀 하나라서, 비밀이 들어간 뒤에 건다
  depends_on = [azapi_resource_action.password]
}
