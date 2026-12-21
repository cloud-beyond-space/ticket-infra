# backend Pod의 워크로드 ID (EKS Pod Identity에 대응). ServiceAccount ticketing/backend 에 연결한다
resource "azurerm_user_assigned_identity" "backend" {
  name                = "${local.namespace}-id-backend"
  resource_group_name = local.resource_group_name
  location            = local.location

  tags = merge(local.tags, {
    Name = "${local.namespace}-id-backend"
  })
}

resource "azurerm_federated_identity_credential" "backend" {
  name                      = "aks-${local.backend.namespace}-${local.backend.service_account}"
  user_assigned_identity_id = azurerm_user_assigned_identity.backend.id

  audience = ["api://AzureADTokenExchange"]
  issuer   = var.aks_oidc_issuer_url
  subject  = "system:serviceaccount:${local.backend.namespace}:${local.backend.service_account}"
}

resource "azurerm_role_assignment" "backend_key_vault" {
  scope                = azurerm_key_vault.this.id
  role_definition_name = local.backend.role
  principal_id         = azurerm_user_assigned_identity.backend.principal_id
  principal_type       = "ServicePrincipal"
}
