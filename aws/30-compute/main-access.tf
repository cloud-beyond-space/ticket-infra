#
# 클러스터 조회 권한 (EKS 액세스 항목)
# 여기에 등록한 IAM 역할과 사용자만 클러스터에 접속할 수 있다. 등록하지 않으면 콘솔에서 노드와 파드가 보이지 않는다.
# 팀원이 자기 계정으로 상태를 볼 수 있게 조회 전용 정책을 붙인다
#
resource "aws_eks_access_entry" "viewer" {
  for_each = toset(local.viewer_users)

  cluster_name  = aws_eks_cluster.this.name
  principal_arn = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:user/${each.value}"
  type          = "STANDARD"
}

resource "aws_eks_access_policy_association" "viewer" {
  for_each = aws_eks_access_entry.viewer

  cluster_name  = aws_eks_cluster.this.name
  principal_arn = each.value.principal_arn
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSViewPolicy"

  access_scope {
    type = "cluster"
  }
}

resource "aws_eks_access_entry" "admin" {
  for_each = toset(local.admin_users)

  cluster_name  = aws_eks_cluster.this.name
  principal_arn = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:user/${each.value}"
  type          = "STANDARD"
}

resource "aws_eks_access_policy_association" "admin" {
  for_each = aws_eks_access_entry.admin

  cluster_name  = aws_eks_cluster.this.name
  principal_arn = each.value.principal_arn
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"

  access_scope {
    type = "cluster"
  }
}

# Terraform을 돌리는 역할 (terraform-apply, GitHub Actions plan, apply)
resource "aws_eks_access_entry" "role" {
  for_each = local.access_roles

  cluster_name  = aws_eks_cluster.this.name
  principal_arn = each.value.principal_arn
  type          = "STANDARD"
}

resource "aws_eks_access_policy_association" "role" {
  for_each = local.access_roles

  cluster_name  = aws_eks_cluster.this.name
  principal_arn = aws_eks_access_entry.role[each.key].principal_arn
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/${each.value.policy}"

  access_scope {
    type = "cluster"
  }
}