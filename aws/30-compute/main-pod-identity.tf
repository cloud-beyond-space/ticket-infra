#
# AWS Load Balancer Controller ↔ 00-iam의 lbc 역할
#
resource "aws_eks_pod_identity_association" "lbc" {
  cluster_name = aws_eks_cluster.this.name

  namespace       = local.pod_identity.lbc.namespace
  service_account = local.pod_identity.lbc.service_account
  role_arn        = local.pod_identity.lbc.role_arn
}

#
# backend 파드 ↔ 비밀값(ticketing/eks/backend) 읽기 역할
# 20-data의 비밀값 ARN이 필요해서 00-iam이 아니라 여기서 만든다 (의존 방향 유지)
#
resource "aws_iam_role" "backend_secrets" {
  name = "${local.namespace}-iamrole-${local.iamrole.name}"

  assume_role_policy   = local.iamrole.assume_role_policy
  permissions_boundary = local.permissions_boundary

  tags = {
    Name = "${local.namespace}-iamrole-${local.iamrole.name}"
  }
}

resource "aws_iam_role_policy" "backend_secrets" {
  name = "read-backend-secret"
  role = aws_iam_role.backend_secrets.id

  policy = local.iamrole.policy
}

resource "aws_eks_pod_identity_association" "backend" {
  cluster_name = aws_eks_cluster.this.name

  namespace       = local.pod_identity.backend.namespace
  service_account = local.pod_identity.backend.service_account
  role_arn        = aws_iam_role.backend_secrets.arn
}

# backend 파드가 S3 files/ 에 파일을 저장 · 조회하는 권한 (구성도 6장)
resource "aws_iam_role_policy" "backend_files" {
  name = "read-write-files"
  role = aws_iam_role.backend_secrets.id

  policy = data.aws_iam_policy_document.backend_files.json
}