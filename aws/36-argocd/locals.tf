locals {
  org     = "OverTheUniverse"
  project = "TicketService"
  owner   = "HwangGyeongYoon"
  region  = "ap-northeast-2"

  cluster_name = data.terraform_remote_state.compute.outputs.eks["main"].name

  # EKS에 설치하는 Argo CD. AKS(azure/bootstrap-argocd)와 같은 버전 · 같은 설정을 쓴다. 바꿀 때 양쪽을 같이 바꾼다
  argocd = {
    name       = "argocd"
    namespace  = "argocd"
    repository = "https://argoproj.github.io/argo-helm"
    chart      = "argo-cd"
    version    = "10.20.6" # Argo CD v3.6.4
    values     = "${path.module}/values/argo-cd.yaml"
  }

  # EKS 앱 자동 배포(Argo CD Application). 켜는 조건은 main-application.tf 머리말에 있다
  ticket_app = {
    enabled         = false
    repo_url        = "https://github.com/cloud-beyond-space/Ticket.git"
    target_revision = "main"
  }
}
