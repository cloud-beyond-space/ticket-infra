data "aws_caller_identity" "current" {}

#
# 팀 정책: terraform-apply 역할의 권한이자, Terraform으로 만드는 모든 IAM 역할의 권한 상한
# 서울만 허용한다. SNS, CloudWatch, S3는 버지니아 북부(us-east-1)도 허용한다 (50-edge의 리전 장애 알림, DR 경보, 점검 페이지)
# KMS도 버지니아 북부를 허용한다. CloudFront가 인증서를 붙일 때 ACM이 호출자 권한으로 kms:DescribeKey 를 부른다(막히면 InvalidViewerCertificate)
#
resource "aws_iam_policy" "team_terraform_apply" {
  name        = local.team_policy.name
  description = local.team_policy.description

  policy = templatefile("${path.module}/policies/team-terraform-apply.json.tftpl", {
    account_id      = data.aws_caller_identity.current.account_id
    protected_roles = var.protected_roles
    audit_bucket    = "${var.audit_bucket_prefix}-${data.aws_caller_identity.current.account_id}"
  })

  # 모든 역할이 이 정책을 쓴다. 실수로 삭제되지 않게 막는다
  lifecycle {
    prevent_destroy = true
  }
}
