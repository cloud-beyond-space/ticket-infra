#
# GitHub Actions OIDC (액세스 키 없이 GitHub Actions → AWS)
#

# GitHub OIDC 발급자 신뢰 등록. 계정에 URL당 하나만 만들 수 있다
resource "aws_iam_openid_connect_provider" "github" {
  url            = local.github_actions_role.oidc_url
  client_id_list = [local.github_actions_role.oidc_audience]

  tags = {
    Name = "${local.namespace}-oidc-github"
  }
  # 실수로 삭제되지 않게 막는다
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_iam_policy" "github_actions" {
  name = "${local.namespace}-iampolicy-${local.github_actions_role.name}"

  policy = data.aws_iam_policy_document.github_actions_ecr_push.json

  tags = {
    Name = "${local.namespace}-iampolicy-${local.github_actions_role.name}"
  }
  # 실수로 삭제되지 않게 막는다
  lifecycle {
    prevent_destroy = true
  }
}

# Ticket 저장소 main 브랜치 전용, ECR push 권한만 가진 역할
resource "aws_iam_role" "github_actions" {
  name = "${local.namespace}-iamrole-${local.github_actions_role.name}"

  assume_role_policy   = data.aws_iam_policy_document.github_actions_assume_role.json
  permissions_boundary = local.permissions_boundary

  tags = {
    Name = "${local.namespace}-iamrole-${local.github_actions_role.name}"
  }
  # 실수로 삭제되지 않게 막는다
  lifecycle {
    prevent_destroy = true
  }

}

resource "aws_iam_role_policy_attachment" "github_actions" {
  role       = aws_iam_role.github_actions.name
  policy_arn = aws_iam_policy.github_actions.arn
}


#
# GitHub Actions: ticket-infra 저장소의 Terraform plan용, apply용 역할
#
resource "aws_iam_role" "github_terraform" {
  for_each = local.github_terraform_roles

  name = "${local.namespace}-iamrole-${each.value.name}"

  assume_role_policy   = data.aws_iam_policy_document.github_terraform_assume_role[each.key].json
  permissions_boundary = local.permissions_boundary

  tags = {
    Name = "${local.namespace}-iamrole-${each.value.name}"
  }

  # 실수로 삭제되지 않게 막는다
  lifecycle {
    prevent_destroy = true
  }
}

# plan: 조회 전용, apply: 팀 정책
resource "aws_iam_role_policy_attachment" "github_terraform" {
  for_each = local.github_terraform_roles

  role       = aws_iam_role.github_terraform[each.key].name
  policy_arn = each.value.policy_arn
}

# plan이 Secrets Manager 값을 읽어 비교할 수 있게 한다
resource "aws_iam_role_policy" "github_terraform_plan_secrets" {
  name   = "read-ticketing-secrets"
  role   = aws_iam_role.github_terraform["plan"].name
  policy = data.aws_iam_policy_document.github_terraform_plan_secrets.json
}