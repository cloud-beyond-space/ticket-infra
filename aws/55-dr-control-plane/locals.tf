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

  # AWS 가 받아 줄 토큰의 대상. v2.0 토큰에는 azp(관리 ID client id)가 있고, AWS 는 azp 가 있으면 aud 대신 azp 를 비교한다
  # azp 가 없는 토큰이 와도 맞도록 aud 값도 함께 둔다. 누구인지는 신뢰 조건의 sub(이 VM 관리 ID 하나)가 정한다
  audiences = [var.identity_client_id, var.audience]

  # Entra ID 가 관리 ID 에 주는 토큰의 발급자. IAM OIDC 공급자 URL 이고, 신뢰 조건 키의 앞부분이 된다
  # api://AzureADTokenExchange 로 받은 토큰은 v2.0 이다(12-31 VM 에서 확인). v1 발급자(sts.windows.net)로 등록하면 InvalidIdentityToken 이 난다
  entra_issuer      = "login.microsoftonline.com/${var.azure_tenant_id}/v2.0"
  k8s_group         = "dr-control-plane" # EKS access entry 가 붙여 주는 쿠버네티스 그룹. dr/control-plane/eks-rbac.yaml 이 이 그룹에 권한을 준다
  role_name         = "${local.namespace}-iamrole-dr-control-plane"
  secret_arn_prefix = "arn:aws:secretsmanager:${local.region}:${local.account_id}:secret:${var.dr_secret_prefix}"
}
