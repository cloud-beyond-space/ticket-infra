#
# CloudWatch 에이전트 역할 (Container Insights: 노드·파드 지표와 로그)
# 30-compute의 amazon-cloudwatch-observability 애드온이 Pod Identity로 넘겨받는다
#
resource "aws_iam_role" "cloudwatch_agent" {
  name = "${local.namespace}-iamrole-${local.cloudwatch_agent_role.name}"

  assume_role_policy   = local.cloudwatch_agent_role.assume_role_policy
  permissions_boundary = local.permissions_boundary

  tags = {
    Name = "${local.namespace}-iamrole-${local.cloudwatch_agent_role.name}"
  }
}

resource "aws_iam_role_policy_attachment" "cloudwatch_agent" {
  role       = aws_iam_role.cloudwatch_agent.name
  policy_arn = local.cloudwatch_agent_role.policy_arn
}
