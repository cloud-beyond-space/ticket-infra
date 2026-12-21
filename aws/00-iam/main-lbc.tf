#
# AWS Load Balancer Controller 역할 (EKS Pod Identity)
#
resource "aws_iam_policy" "lbc" {
  name = "${local.namespace}-iampolicy-${local.lbc_role.name}"

  policy = local.lbc_role.policy_document

  tags = {
    Name = "${local.namespace}-iampolicy-${local.lbc_role.name}"
  }
}

resource "aws_iam_role" "lbc" {
  name = "${local.namespace}-iamrole-${local.lbc_role.name}"

  assume_role_policy   = local.lbc_role.assume_role_policy
  permissions_boundary = local.permissions_boundary

  tags = {
    Name = "${local.namespace}-iamrole-${local.lbc_role.name}"
  }
}

resource "aws_iam_role_policy_attachment" "lbc" {
  role       = aws_iam_role.lbc.name
  policy_arn = aws_iam_policy.lbc.arn
}
