# 30-compute · 20-data에서 읽는다: data.terraform_remote_state.iam.outputs.iamrole["eks-cluster"].arn, iamrole["backup"].arn: data.terraform_remote_state.iam.outputs.iamrole["eks-cluster"].arn
output "iamrole" {
  value = {
    (local.eks_cluster_role.name) = {
      name = aws_iam_role.eks_cluster.name
      arn  = aws_iam_role.eks_cluster.arn
    }
    (local.eks_node_role.name) = {
      name = aws_iam_role.eks_node.name
      arn  = aws_iam_role.eks_node.arn
    }
    (local.lbc_role.name) = {
      name = aws_iam_role.lbc.name
      arn  = aws_iam_role.lbc.arn
    }
    (local.cloudwatch_agent_role.name) = {
      name = aws_iam_role.cloudwatch_agent.name
      arn  = aws_iam_role.cloudwatch_agent.arn
    }
    (local.backup_role.name) = {
      name = aws_iam_role.backup.name
      arn  = aws_iam_role.backup.arn
    }
  }
}


# Ticket 저장소 Secrets(AWS_ROLE_ARN)에 등록한다
output "github_actions" {
  value = {
    role_arn          = aws_iam_role.github_actions.arn
    oidc_provider_arn = aws_iam_openid_connect_provider.github.arn
  }
}


# ticket-infra 저장소 Secrets에 등록한다. plan: AWS_PLAN_ROLE_ARN, apply: AWS_APPLY_ROLE_ARN과 AWS_ROLE_ARN
# 30-compute에서도 읽어 EKS 접근 권한을 준다
output "github_terraform" {
  value = {
    for key, role in aws_iam_role.github_terraform : key => {
      name = role.name
      arn  = role.arn
    }
  }
}