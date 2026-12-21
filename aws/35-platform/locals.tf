locals {
  org     = "OverTheUniverse"
  project = "TicketService"
  owner   = "HwangGyeongYoon"
  region  = "ap-northeast-2"

  namespace = lower("${local.org}-${local.project}") # overtheuniverse-ticketservice

  cluster_name = data.terraform_remote_state.compute.outputs.eks["main"].name
  vpc_id       = data.terraform_remote_state.network.outputs.vpc["main"].id

  # AWS Load Balancer Controller. Ingress를 보고 ALB를 만든다.
  # IAM 역할은 00-iam, ServiceAccount와의 연결(Pod Identity)은 30-compute가 이미 만들어 두었다.
  # ServiceAccount 이름과 네임스페이스는 그 연결과 같아야 한다
  lbc = {
    name            = "aws-load-balancer-controller"
    repository      = "https://aws.github.io/eks-charts"
    chart           = "aws-load-balancer-controller"
    version         = "3.8.0"
    namespace       = "kube-system"
    service_account = "aws-load-balancer-controller"
  }
}
