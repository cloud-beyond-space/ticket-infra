# Argo CD 본체를 설치한다. 어떤 앱을 배포할지(Application)는 main-application.tf 에서 연결한다(기본 꺼짐).
# 그래서 이 계층을 적용해도 지금 떠 있는 앱은 바뀌지 않는다
resource "helm_release" "argocd" {
  name             = local.argocd.name
  namespace        = local.argocd.namespace
  create_namespace = true

  repository = local.argocd.repository
  chart      = local.argocd.chart
  version    = local.argocd.version

  values = [file(local.argocd.values)]

  # 파드가 뜰 때까지 기다린다. 안 뜨면 apply가 실패로 끝난다
  wait    = true
  timeout = 600
}
