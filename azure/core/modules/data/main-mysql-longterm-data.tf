# MySQL 장기 보관(주간 덤프, 5년). 덤프 작업 Pod가 쓸 네트워크 경로와 ID 연결만 만든다(ID와 권한은 global이 만든다)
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
resource "azurerm_federated_identity_credential" "mysql_longterm_data" {
  count = local.mysql_longterm_data.enabled ? 1 : 0

  name                      = "aks-${local.mysql_longterm_data.namespace}-${local.mysql_longterm_data.service_account}"
  user_assigned_identity_id = var.identity["mysql_longterm_data"].id

  audience = ["api://AzureADTokenExchange"]
  issuer   = var.aks_oidc_issuer_url
  subject  = "system:serviceaccount:${local.mysql_longterm_data.namespace}:${local.mysql_longterm_data.service_account}"
}
