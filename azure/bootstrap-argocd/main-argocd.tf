resource "helm_release" "argocd" {
  name             = local.argocd.server.name
  namespace        = local.argocd.namespace
  create_namespace = true

  repository = local.argocd.repository
  chart      = local.argocd.server.chart
  version    = local.argocd.server.version

  values = [file(local.argocd.server.values)]

  # 노드가 부족하면 클러스터 오토스케일러가 노드를 추가하므로 준비까지 시간이 소요된다
  timeout = 600
}

resource "helm_release" "argocd_apps" {
  name      = local.argocd.apps.name
  namespace = local.argocd.namespace

  repository = local.argocd.repository
  chart      = local.argocd.apps.chart
  version    = local.argocd.apps.version

  # AGIC 설정 중 Azure에서 읽어야 하는 값만 여기서 채운다. 나머지는 values 파일에 있다
  values = [
    file(local.argocd.apps.values),
    yamlencode({
      applications = {
        agic = {
          source = {
            helm = {
              valuesObject = {
                appgw = { applicationGatewayID = local.agic.gateway_id }
                armAuth = {
                  type             = "workloadIdentity"
                  identityClientID = data.azurerm_user_assigned_identity.agic.client_id
                }
              }
            }
          }
        }
      }
    }),
  ]

  # Application CRD가 Argo CD 설치로 생성되므로 Argo CD 다음에 설치하고, 삭제는 반대 순서로 진행한다
  depends_on = [helm_release.argocd]
}
