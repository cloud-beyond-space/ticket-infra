#
# DR 팀 CI 역할: GitHub Actions(dr.control-plane.deploy) 가 aws/55-dr-control-plane 을 apply 할 때 맡는다
#   이 스택만 AWS 담당이 처음 한 번 apply 한다. 그 뒤 55 스택은 CI 가 VM 과 같은 실행에서 apply 한다
#   (관리 ID object ID · AKS OIDC 주소를 같은 잡에서 넘기므로 사람이 값을 옮기지 않는다)
#
# 권한 범위
#   - S3 state: 55 스택 state 읽기 · 쓰기, 55 가 읽는 10-network · 20-data · 30-compute · 50-edge 읽기
#   - IAM: 55 가 만드는 역할 2개 · 정책 1개 · OIDC 공급자(Entra ID, AKS)만. 역할을 만들 때 팀 권한 경계를 꼭 붙여야 한다
#   - DR 감시 파드(dr-probe · dr-monitor) 설치: 그 두 계정의 비밀 만들기 · 읽기, RDS 관리자 비밀 읽기(RDS 에 dr_probe 계정을 만든다), RDS 주소 · 지표 조회
#     RDS 를 다시 만들면 관리자 비밀 ARN 이 바뀐다. EKS access entry 도 사라지므로 인프라를 다시 올리면 이 스택도 다시 apply 한다
#   - EKS: 55 가 만드는 access entry, 그리고 EKS 안 Role(eks-rbac.yaml)을 넣으려고 이 역할에 클러스터 관리자 access entry
# 팀 규칙대로 이 역할에도 권한 경계(team-terraform-apply)를 붙인다

data "aws_caller_identity" "current" {}

# GitHub OIDC 공급자는 00-iam 이 이미 만들었다(계정에 URL 당 하나)
data "aws_iam_openid_connect_provider" "github" {
  url = "https://token.actions.githubusercontent.com"
}

# RDS 관리자 비밀의 ARN
data "terraform_remote_state" "data_layer" {
  backend = "s3"

  config = {
    bucket = local.state_bucket
    key    = "aws/20-data/terraform.tfstate"
    region = local.region
  }
}

data "aws_iam_policy_document" "assume" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [data.aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = local.github_subjects
    }
  }
}

data "aws_iam_policy_document" "ci" {
  statement {
    sid       = "StateList"
    actions   = ["s3:ListBucket"]
    resources = ["arn:aws:s3:::${local.state_bucket}"]
  }

  statement {
    sid     = "StateRead"
    actions = ["s3:GetObject"]
    resources = [
      for k in ["10-network", "20-data", "30-compute", "50-edge"] :
      "arn:aws:s3:::${local.state_bucket}/aws/${k}/terraform.tfstate"
    ]
  }

  statement {
    sid     = "StateWrite55"
    actions = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = [
      "arn:aws:s3:::${local.state_bucket}/aws/55-dr-control-plane/terraform.tfstate",
      "arn:aws:s3:::${local.state_bucket}/aws/55-dr-control-plane/terraform.tfstate.tflock",
    ]
  }

  statement {
    sid = "Read"
    actions = [
      "iam:GetOpenIDConnectProvider", "iam:ListOpenIDConnectProviders",
      "iam:GetRole", "iam:GetRolePolicy", "iam:ListRolePolicies", "iam:ListAttachedRolePolicies", "iam:ListInstanceProfilesForRole",
      "iam:GetPolicy", "iam:GetPolicyVersion", "iam:ListPolicyVersions",
      "eks:DescribeCluster", "eks:DescribeAccessEntry", "eks:ListAccessEntries", "eks:ListAssociatedAccessPolicies",
      "ec2:DescribeNetworkAcls",
      "rds:DescribeDBInstances", "cloudwatch:GetMetricStatistics", # dr/control-plane/ci-agents.sh
    ]
    resources = ["*"]
  }

  # dr-probe · dr-monitor 설치 (dr/control-plane/ci-agents.sh). 이 두 이름의 비밀만 만들고 읽는다. 바꾸기 · 지우기는 없다
  statement {
    sid       = "DrAgentSecrets"
    actions   = ["secretsmanager:CreateSecret", "secretsmanager:DescribeSecret", "secretsmanager:GetSecretValue"]
    resources = [for n in ["probe", "monitor"] : "arn:aws:secretsmanager:${local.region}:${local.account_id}:secret:ticketing/dr/${n}*"]
  }

  statement {
    sid       = "RdsMasterSecretRead"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [data.terraform_remote_state.data_layer.outputs.db["main"].master_user_secret_arn]
  }

  statement {
    sid = "OidcProviders"
    actions = [
      "iam:CreateOpenIDConnectProvider", "iam:DeleteOpenIDConnectProvider", "iam:UpdateOpenIDConnectProviderThumbprint",
      "iam:AddClientIDToOpenIDConnectProvider", "iam:RemoveClientIDFromOpenIDConnectProvider",
      "iam:TagOpenIDConnectProvider", "iam:UntagOpenIDConnectProvider",
    ]
    resources = [
      "arn:aws:iam::${local.account_id}:oidc-provider/login.microsoftonline.com/*", # Entra ID v2.0 (DR 실행 VM)
      "arn:aws:iam::${local.account_id}:oidc-provider/sts.windows.net/*",           # 예전 v1 발급자. 55 가 지울 때 필요하다
      "arn:aws:iam::${local.account_id}:oidc-provider/*.oic.prod-aks.azure.com/*",  # AKS (dr-monitor)
    ]
  }

  # 역할을 만들 때는 팀 권한 경계를 꼭 붙여야 한다
  statement {
    sid       = "CreateRoleWithBoundary"
    actions   = ["iam:CreateRole", "iam:PutRolePermissionsBoundary"]
    resources = [for r in local.managed_roles : "arn:aws:iam::${local.account_id}:role/${r}"]

    condition {
      test     = "StringEquals"
      variable = "iam:PermissionsBoundary"
      values   = [local.permissions_boundary]
    }
  }

  statement {
    sid = "ManageRoles"
    actions = [
      "iam:DeleteRole", "iam:UpdateRole", "iam:UpdateAssumeRolePolicy", "iam:TagRole", "iam:UntagRole",
      "iam:PutRolePolicy", "iam:DeleteRolePolicy", "iam:AttachRolePolicy", "iam:DetachRolePolicy",
    ]
    resources = [for r in local.managed_roles : "arn:aws:iam::${local.account_id}:role/${r}"]
  }

  statement {
    sid = "ManagePolicies"
    actions = [
      "iam:CreatePolicy", "iam:DeletePolicy", "iam:CreatePolicyVersion", "iam:DeletePolicyVersion",
      "iam:TagPolicy", "iam:UntagPolicy",
    ]
    resources = [for p in local.managed_policies : "arn:aws:iam::${local.account_id}:policy/${p}"]
  }

  statement {
    sid     = "EksAccessEntry"
    actions = ["eks:CreateAccessEntry", "eks:DeleteAccessEntry", "eks:UpdateAccessEntry", "eks:TagResource", "eks:UntagResource"]
    resources = [
      "arn:aws:eks:${local.region}:${local.account_id}:cluster/${local.eks_name}",
      "arn:aws:eks:${local.region}:${local.account_id}:access-entry/${local.eks_name}/*",
    ]
  }
}

resource "aws_iam_role" "ci" {
  name                 = local.role_name
  assume_role_policy   = data.aws_iam_policy_document.assume.json
  permissions_boundary = local.permissions_boundary
  max_session_duration = 3600

  tags = { Name = local.role_name }
}

resource "aws_iam_role_policy" "ci" {
  name   = "dr-ci-apply-55"
  role   = aws_iam_role.ci.id
  policy = data.aws_iam_policy_document.ci.json
}

# EKS 안 Role(dr/control-plane/eks-rbac.yaml: ClusterRole · Role)을 넣으려면 클러스터 관리자 권한이 필요하다
resource "aws_eks_access_entry" "ci" {
  cluster_name  = local.eks_name
  principal_arn = aws_iam_role.ci.arn
  type          = "STANDARD"
}

resource "aws_eks_access_policy_association" "ci" {
  cluster_name  = local.eks_name
  principal_arn = aws_iam_role.ci.arn
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"

  access_scope {
    type = "cluster"
  }

  depends_on = [aws_eks_access_entry.ci]
}
