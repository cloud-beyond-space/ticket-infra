resource "aws_iam_role" "sync" {
  name = "${local.namespace}-iamrole-sync"

  assume_role_policy   = data.aws_iam_policy_document.lambda_assume_role.json
  permissions_boundary = local.permissions_boundary

  tags = {
    Name = "${local.namespace}-iamrole-sync"
  }
}

resource "aws_iam_role_policy_attachment" "sync_vpc_access" {
  role       = aws_iam_role.sync.name
  policy_arn = data.aws_iam_policy.lambda_vpc_access.arn
}

resource "aws_iam_role_policy" "sync" {
  name = "sync"
  role = aws_iam_role.sync.id

  policy = data.aws_iam_policy_document.sync.json
}
