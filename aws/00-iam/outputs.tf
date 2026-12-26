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
