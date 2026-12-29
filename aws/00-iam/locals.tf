locals {
  org     = "OverTheUniverse"
  project = "TicketService"
  owner   = "HwangGyeongYoon"
  region  = "ap-northeast-2"

  namespace = lower("${local.org}-${local.project}")

  # 팀 규칙: Terraform으로 만드는 모든 IAM 역할에 권한 상한을 넣는다
  permissions_boundary = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:policy/team-terraform-apply"

  eks_cluster_role = {
    name = "eks-cluster"

    assume_role_policy = data.aws_iam_policy_document.eks_cluster_assume_role.json
    policy_arn         = data.aws_iam_policy.eks_cluster.arn
  }

  eks_node_role = {
    name = "eks-node"

    assume_role_policy = data.aws_iam_policy_document.eks_node_assume_role.json
    policy_arns = [
      data.aws_iam_policy.eks_worker_node.arn,
      data.aws_iam_policy.eks_cni.arn,
      data.aws_iam_policy.ecr_read_only.arn,
      data.aws_iam_policy.ssm_core.arn, # 노드 접속은 SSH 대신 SSM
    ]
  }

  lbc_role = {
    name = "lbc" # AWS Load Balancer Controller

    assume_role_policy = data.aws_iam_policy_document.eks_pod_identity_assume_role.json
    policy_document    = file("${path.module}/policies/aws-load-balancer-controller.json") # 공식 저장소 iam_policy.json
  }

  cloudwatch_agent_role = {
    name = "cloudwatch-agent"

    assume_role_policy = data.aws_iam_policy_document.eks_pod_identity_assume_role.json
    policy_arn         = data.aws_iam_policy.cloudwatch_agent.arn
  }

  # AWS Backup: RDS · S3 백업과 복구 (20-data의 백업 계획이 쓴다)
  backup_role = {
    name = "backup"

    assume_role_policy = data.aws_iam_policy_document.backup_assume_role.json
    policy_arns = [
      data.aws_iam_policy.backup.arn,            # 백업 (RDS 등)
      data.aws_iam_policy.backup_restore.arn,    # 복구 (RDS 등)
      data.aws_iam_policy.backup_s3.arn,         # S3 백업
      data.aws_iam_policy.backup_s3_restore.arn, # S3 복구
    ]
  }

  # GitHub Actions OIDC: Ticket 저장소 main 브랜치가 ECR에 이미지를 올릴 때 쓰는 역할
  github = {
    owner    = "cloud-beyond-space"
    owner_id = "369734254" # gh api orgs/cloud-beyond-space --jq .id (azure/global/locals.tf와 같은 값)
    repo     = "Ticket"
    repo_id  = "1455993479" # gh api repos/cloud-beyond-space/Ticket --jq .id
    branch   = "main"
  }

  github_actions_role = {
    name = "github-actions-ecr"

    oidc_url      = "https://token.actions.githubusercontent.com"
    oidc_audience = "sts.amazonaws.com" # aws-actions/configure-aws-credentials 기본값

    # 이름 형식과 불변(owner@id/repo@id) 형식 subject 둘 다 허용 (azure/global/locals.tf와 같은 방식)
    subjects = [
      "repo:${local.github.owner}/${local.github.repo}:ref:refs/heads/${local.github.branch}",
      "repo:${local.github.owner}@${local.github.owner_id}/${local.github.repo}@${local.github.repo_id}:ref:refs/heads/${local.github.branch}",
    ]

    # 30-compute의 ECR 이름 규칙: {namespace}-ecr-{backend|frontend}
    ecr_repository_arns = [
      for name in ["backend", "frontend"] :
      "arn:aws:ecr:${local.region}:${data.aws_caller_identity.current.account_id}:repository/${local.namespace}-ecr-${name}"
    ]
  }

  # GitHub Actions OIDC: ticket-infra 저장소가 Terraform plan, apply를 돌릴 때 쓰는 역할
  github_infra = {
    repo    = "ticket-infra"
    repo_id = "1497139925" # gh api repos/cloud-beyond-space/ticket-infra --jq .id
  }

  # subjects: 로그인을 허용할 실행. plan은 PR과 main, apply는 main만
  github_terraform_roles = {
    plan = {
      name       = "github-actions-tf-plan"
      subjects   = ["pull_request", "ref:refs/heads/main"]
      policy_arn = data.aws_iam_policy.read_only.arn # 조회만
    }
    apply = {
      name       = "github-actions-tf-apply"
      subjects   = ["ref:refs/heads/main"]
      policy_arn = local.permissions_boundary # terraform-apply 역할과 같은 팀 정책
    }
  }
}

