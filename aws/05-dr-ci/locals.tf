locals {
  org       = "OverTheUniverse"
  project   = "TicketService"
  region    = "ap-northeast-2"
  namespace = lower("${local.org}-${local.project}")

  default_tags = {
    Organization = local.org
    Project      = local.project
    ManagedBy    = "Terraform"
    Purpose      = "dr-ci"
  }

  account_id           = data.aws_caller_identity.current.account_id
  permissions_boundary = "arn:aws:iam::${local.account_id}:policy/team-terraform-apply" # 팀 규칙 (00-iam 과 같다)
  state_bucket         = "overtheuniverse-ticketservice-tfstate"
  eks_name             = "${local.namespace}-eks-main"

  # ticket-infra 저장소의 environment: dev 잡만 (dr.control-plane.deploy 워크플로)
  # 이름 형식 · 불변(owner@id/repo@id) 형식 둘 다 허용 (00-iam · azure/global 과 같은 방식)
  github = {
    owner    = "cloud-beyond-space"
    owner_id = "369734254"
    repo     = "ticket-infra"
    repo_id  = "1497139925" # azure/global/locals.tf 의 ticket-infra
  }
  github_subjects = [
    "repo:${local.github.owner}/${local.github.repo}:environment:dev",
    "repo:${local.github.owner}@${local.github.owner_id}/${local.github.repo}@${local.github.repo_id}:environment:dev",
  ]

  role_name = "${local.namespace}-iamrole-dr-ci"

  # 55 스택이 만드는 IAM 이름 (이 역할이 만들고 고칠 수 있는 것)
  managed_roles    = ["${local.namespace}-iamrole-dr-control-plane", "${local.namespace}-iamrole-dr-monitor-aks"]
  managed_policies = ["${local.namespace}-iampolicy-dr-control-plane"]
}
