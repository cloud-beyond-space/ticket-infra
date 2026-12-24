# 클러스터 안의 Prometheus가 remote_write 할 때 쓰는 관리 ID. 지표 쓰기만 할 수 있다
resource "azurerm_user_assigned_identity" "remote_write" {
  name                = local.remote_write.identity_name
  resource_group_name = local.resource_group_name
  location            = local.location

  tags = local.remote_write.tags
}

# issuer는 클러스터를 새로 만들면 바뀐다. 다시 apply하면 새 값으로 맞춰진다
resource "azurerm_federated_identity_credential" "remote_write" {
  name                      = local.remote_write.credential_name
  user_assigned_identity_id = azurerm_user_assigned_identity.remote_write.id

  audience = ["api://AzureADTokenExchange"]
  issuer   = data.azurerm_kubernetes_cluster.this.oidc_issuer_url
  subject  = "system:serviceaccount:${local.remote_write.namespace}:${local.remote_write.service_account}"
}

# 작업 영역이 만들어질 때 함께 생긴 기본 수집 규칙에만 쓴다
resource "azurerm_role_assignment" "remote_write" {
  scope                = azurerm_monitor_workspace.this.default_data_collection_rule_id
  role_definition_name = local.remote_write.role
  principal_id         = azurerm_user_assigned_identity.remote_write.principal_id
  principal_type       = "ServicePrincipal"
}
