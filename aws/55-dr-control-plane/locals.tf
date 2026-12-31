locals {
  org     = "OverTheUniverse"
  project = "TicketService"
  region  = "ap-northeast-2"

  namespace = lower("${local.org}-${local.project}")

  default_tags = {
    Organization = local.org
    Project      = local.project
    ManagedBy    = "Terraform"
    Purpose      = "dr-control-plane"
  }

  account_id = data.aws_caller_identity.current.account_id

  # 역할 권한 상한. 팀 규칙 (00-iam 과 같다)
  permissions_boundary = coalesce(var.permissions_boundary_arn, "arn:aws:iam::${local.account_id}:policy/team-terraform-apply")

  # 다른 계층 output (이름 규칙이 바뀌어도 state 값을 따른다)
  eks_name = data.terraform_remote_state.compute.outputs.eks["main"].name
  rds      = data.terraform_remote_state.data_layer.outputs.db["main"]
  rds_id   = "${local.namespace}-db-main"
  health_ids = compact(concat(
    [for k, v in data.terraform_remote_state.edge.outputs.health_check : v.id],
    [for k, v in data.terraform_remote_state.edge.outputs.dr_health_check : v if v != null],
  ))

  # Entra ID 가 관리 ID 에 주는 토큰의 발급자. IAM OIDC 공급자 URL 이고, 신뢰 조건 키의 앞부분이 된다
  entra_issuer      = "sts.windows.net/${var.azure_tenant_id}/"
  k8s_group         = "dr-control-plane" # EKS access entry 가 붙여 주는 쿠버네티스 그룹. dr/control-plane/eks-rbac.yaml 이 이 그룹에 권한을 준다
  role_name         = "${local.namespace}-iamrole-dr-control-plane"
  secret_arn_prefix = "arn:aws:secretsmanager:${local.region}:${local.account_id}:secret:${var.dr_secret_prefix}"
}
