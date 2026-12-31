#
# DR 팀 CI 역할: GitHub Actions(dr.control-plane.deploy) 가 aws/55-dr-control-plane 을 apply 할 때 맡는다
#   이 스택만 AWS 담당이 처음 한 번 apply 한다. 그 뒤 55 스택은 CI 가 VM 과 같은 실행에서 apply 한다
#   (관리 ID object ID · AKS OIDC 주소를 같은 잡에서 넘기므로 사람이 값을 옮기지 않는다)
#
# 권한 범위
#   - S3 state: 55 스택 state 읽기 · 쓰기, 55 가 읽는 10-network · 20-data · 30-compute · 50-edge 읽기
#   - IAM: 55 가 만드는 역할 2개 · 정책 1개 · OIDC 공급자(Entra ID, AKS)만. 역할을 만들 때 팀 권한 경계를 꼭 붙여야 한다
#   - EKS: 55 가 만드는 access entry, 그리고 EKS 안 Role(eks-rbac.yaml)을 넣으려고 이 역할에 클러스터 관리자 access entry
# 팀 규칙대로 이 역할에도 권한 경계(team-terraform-apply)를 붙인다

data "aws_caller_identity" "current" {}

# GitHub OIDC 공급자는 00-iam 이 이미 만들었다(계정에 URL 당 하나)
data "aws_iam_openid_connect_provider" "github" {
  url = "https://token.actions.githubusercontent.com"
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
    ]
    resources = ["*"]
  }

  statement {
    sid = "OidcProviders"
    actions = [
      "iam:CreateOpenIDConnectProvider", "iam:DeleteOpenIDConnectProvider", "iam:UpdateOpenIDConnectProviderThumbprint",
      "iam:AddClientIDToOpenIDConnectProvider", "iam:RemoveClientIDFromOpenIDConnectProvider",
      "iam:TagOpenIDConnectProvider", "iam:UntagOpenIDConnectProvider",
    ]
    resources = [
      "arn:aws:iam::${local.account_id}:oidc-provider/sts.windows.net/*",          # Entra ID (DR 실행 VM)
      "arn:aws:iam::${local.account_id}:oidc-provider/*.oic.prod-aks.azure.com/*", # AKS (dr-monitor)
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
