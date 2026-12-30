locals {
  org         = "OverTheUniverse"
  project     = "TicketService"
  environment = var.env

  namespace = "${local.org}-${local.project}-${local.environment}"

  # core의 platform 계층이 생성한 클러스터 이름 · Resource Group과 같은 규칙이다
  aks = {
    name                = "${local.namespace}-aks-main"
    resource_group_name = "${local.namespace}-rg-core"

    # AKS Entra ID 서버 앱 ID(모든 테넌트 공통 상수). kubelogin이 이 대상에 대한 토큰을 발급한다
    server_id = "6dae42f8-4368-4678-94ff-3960e28e3630"
  }

  argocd = {
    namespace  = "argocd"
    repository = "https://argoproj.github.io/argo-helm"

    # Argo CD 본체
    server = {
      name    = "argocd"
      chart   = "argo-cd"
      version = "10.20.6" # Argo CD v3.6.4
      values  = "${path.module}/values/argo-cd.yaml"
    }

    # root Application. k8s/argocd/ 의 Application들을 동기화한다. 이후 앱 · add-on 추가는 Git 변경으로 진행한다
    apps = {
      name    = "argocd-apps"
      chart   = "argocd-apps"
      version = "2.0.9"
      values  = "${path.module}/values/argocd-apps.yaml"
    }
  }
}
