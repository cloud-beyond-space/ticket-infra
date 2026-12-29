# 신뢰 정책: 누가 이 역할을 넘겨받을 수 있는가
data "aws_iam_policy_document" "eks_cluster_assume_role" {
  statement {
    actions = ["sts:AssumeRole", "sts:TagSession"]
    effect  = "Allow"

    principals {
      type        = "Service"
      identifiers = ["eks.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "eks_node_assume_role" {
  statement {
    actions = ["sts:AssumeRole"]
    effect  = "Allow"

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

# EKS Pod Identity: 클러스터 OIDC 없이 파드에 역할을 준다 (연결은 30-compute에서)
data "aws_iam_policy_document" "eks_pod_identity_assume_role" {
  statement {
    actions = ["sts:AssumeRole", "sts:TagSession"]
    effect  = "Allow"

    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }
  }
}

# AWS 관리형 정책
data "aws_iam_policy" "eks_cluster" {
  name = "AmazonEKSClusterPolicy"
}

data "aws_iam_policy" "eks_worker_node" {
  name = "AmazonEKSWorkerNodePolicy"
}

data "aws_iam_policy" "eks_cni" {
  name = "AmazonEKS_CNI_Policy"
}

data "aws_iam_policy" "ecr_read_only" {
  name = "AmazonEC2ContainerRegistryReadOnly"
}

data "aws_iam_policy" "ssm_core" {
  name = "AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy" "cloudwatch_agent" {
  name = "CloudWatchAgentServerPolicy"
}


data "aws_caller_identity" "current" {}

# GitHub Actions 신뢰 정책: Ticket 저장소 main 브랜치의 OIDC 토큰만 역할을 넘겨받을 수 있다
data "aws_iam_policy_document" "github_actions_assume_role" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    effect  = "Allow"

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = [local.github_actions_role.oidc_audience]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = local.github_actions_role.subjects
    }
  }
}

# GitHub Actions 권한: ECR 로그인 + backend·frontend 저장소에 push
data "aws_iam_policy_document" "github_actions_ecr_push" {
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"] # 리소스 단위로 제한할 수 없는 액션
    resources = ["*"]
  }

  statement {
    sid = "EcrPush"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
      "ecr:InitiateLayerUpload",
      "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload",
      "ecr:PutImage",
    ]
    resources = local.github_actions_role.ecr_repository_arns
  }
}
# AWS Backup 역할 (RDS · S3 백업과 복구)
data "aws_iam_policy_document" "backup_assume_role" {
  statement {
    actions = ["sts:AssumeRole"]
    effect  = "Allow"

    principals {
      type        = "Service"
      identifiers = ["backup.amazonaws.com"]
    }
  }
}

data "aws_iam_policy" "backup" {
  name = "AWSBackupServiceRolePolicyForBackup"
}

data "aws_iam_policy" "backup_restore" {
  name = "AWSBackupServiceRolePolicyForRestores"
}

data "aws_iam_policy" "backup_s3" {
  name = "AWSBackupServiceRolePolicyForS3Backup"
}

data "aws_iam_policy" "backup_s3_restore" {
  name = "AWSBackupServiceRolePolicyForS3Restore"
}

# AWS 관리형 조회 전용 정책 (Terraform plan용 역할)
data "aws_iam_policy" "read_only" {
  name = "ReadOnlyAccess"
}

# GitHub Actions 신뢰 정책: ticket-infra 저장소의 정해진 실행만 역할을 넘겨받을 수 있다
data "aws_iam_policy_document" "github_terraform_assume_role" {
  for_each = local.github_terraform_roles

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    effect  = "Allow"

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = [local.github_actions_role.oidc_audience]
    }

    # ticket-infra는 불변 형식(조직@ID/저장소@ID)의 subject를 보낸다
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values = [
        for s in each.value.subjects :
        "repo:${local.github.owner}@${local.github.owner_id}/${local.github_infra.repo}@${local.github_infra.repo_id}:${s}"
      ]
    }
  }
}

# plan은 이미 만든 Secrets Manager 값도 읽어 비교한다. ReadOnlyAccess에는 값을 읽는 권한이 없어 따로 준다
data "aws_iam_policy_document" "github_terraform_plan_secrets" {
  statement {
    sid       = "ReadTicketingSecrets"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = ["arn:aws:secretsmanager:${local.region}:${data.aws_caller_identity.current.account_id}:secret:ticketing/*"]
  }
}