# AGIC Pod의 워크로드 ID. AGIC는 bootstrap-argocd가 Argo CD로 설치한다(values/argocd-apps.yaml 의 agic)
# AKS 애드온을 쓰지 않는 이유: 애드온은 AKS를 만들 때마다 Azure가 새 ID를 만들어서 권한을 미리 줄 수 없다
resource "azurerm_federated_identity_credential" "agic" {
  name                      = "aks-${local.agic.namespace}-${local.agic.service_account}"
  user_assigned_identity_id = var.identity["agic"].id

  audience = ["api://AzureADTokenExchange"]
  issuer   = azurerm_kubernetes_cluster.this.oidc_issuer_url
  subject  = "system:serviceaccount:${local.agic.namespace}:${local.agic.service_account}"
}
