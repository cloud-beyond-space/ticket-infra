# backend Pod의 워크로드 ID (EKS Pod Identity에 대응). ServiceAccount ticketing/backend 에 연결한다
# ID와 권한(Key Vault 읽기)은 global이 만든다
resource "azurerm_federated_identity_credential" "backend" {
  name                      = "aks-${local.backend.namespace}-${local.backend.service_account}"
  user_assigned_identity_id = var.identity["backend"].id

  audience = ["api://AzureADTokenExchange"]
  issuer   = var.aks_oidc_issuer_url
  subject  = "system:serviceaccount:${local.backend.namespace}:${local.backend.service_account}"
}
