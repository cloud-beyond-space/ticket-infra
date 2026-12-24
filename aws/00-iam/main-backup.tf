#
# AWS Backup 역할 (RDS · S3 백업과 복구)
# 20-data의 백업 계획이 이 역할로 백업한다
#
resource "aws_iam_role" "backup" {
  name = "${local.namespace}-iamrole-${local.backup_role.name}"

  assume_role_policy   = local.backup_role.assume_role_policy
  permissions_boundary = local.permissions_boundary

  tags = {
    Name = "${local.namespace}-iamrole-${local.backup_role.name}"
  }
}

resource "aws_iam_role_policy_attachment" "backup_0" {
  role       = aws_iam_role.backup.name
  policy_arn = local.backup_role.policy_arns[0]
}

resource "aws_iam_role_policy_attachment" "backup_1" {
  role       = aws_iam_role.backup.name
  policy_arn = local.backup_role.policy_arns[1]
}

resource "aws_iam_role_policy_attachment" "backup_2" {
  role       = aws_iam_role.backup.name
  policy_arn = local.backup_role.policy_arns[2]
}

resource "aws_iam_role_policy_attachment" "backup_3" {
  role       = aws_iam_role.backup.name
  policy_arn = local.backup_role.policy_arns[3]
}