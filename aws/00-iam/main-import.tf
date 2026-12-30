#
# 이미 있는 리소스 가져오기 (state 를 잃었을 때 한 번만)
#   terraform apply -var import_existing=true
# 가져오는 것: 역할 6개, 정책 2개, GitHub OIDC 발급자, 역할에 붙어 있는 정책 연결 12개
# 가져오지 않는 것: GitHub Actions Terraform 역할(github-actions-tf-plan, -tf-apply). AWS에 없으므로 새로 만든다
# 끝나면 변수 없이 plan 해서 바뀌는 것이 없는지 확인한다. 기본값(false)에서는 아래 블록이 아무 일도 하지 않는다
#
locals {
  import_once = var.import_existing ? toset(["this"]) : toset([])

  # 가져올 때는 리소스가 아직 state 에 없어 ARN 을 이름으로 조립한다
  import_arn_prefix = "arn:aws:iam::${data.aws_caller_identity.current.account_id}"
  import_policy_arn = {
    lbc            = "${local.import_arn_prefix}:policy/${local.namespace}-iampolicy-${local.lbc_role.name}"
    github_actions = "${local.import_arn_prefix}:policy/${local.namespace}-iampolicy-${local.github_actions_role.name}"
  }
}

# GitHub OIDC 발급자
import {
  for_each = local.import_once

  to = aws_iam_openid_connect_provider.github
  id = "${local.import_arn_prefix}:oidc-provider/${trimprefix(local.github_actions_role.oidc_url, "https://")}"
}

# 정책
import {
  for_each = local.import_once

  to = aws_iam_policy.lbc
  id = local.import_policy_arn.lbc
}

import {
  for_each = local.import_once

  to = aws_iam_policy.github_actions
  id = local.import_policy_arn.github_actions
}

# 역할
import {
  for_each = local.import_once

  to = aws_iam_role.eks_cluster
  id = "${local.namespace}-iamrole-${local.eks_cluster_role.name}"
}

import {
  for_each = local.import_once

  to = aws_iam_role.eks_node
  id = "${local.namespace}-iamrole-${local.eks_node_role.name}"
}

import {
  for_each = local.import_once

  to = aws_iam_role.lbc
  id = "${local.namespace}-iamrole-${local.lbc_role.name}"
}

import {
  for_each = local.import_once

  to = aws_iam_role.cloudwatch_agent
  id = "${local.namespace}-iamrole-${local.cloudwatch_agent_role.name}"
}

import {
  for_each = local.import_once

  to = aws_iam_role.backup
  id = "${local.namespace}-iamrole-${local.backup_role.name}"
}

import {
  for_each = local.import_once

  to = aws_iam_role.github_actions
  id = "${local.namespace}-iamrole-${local.github_actions_role.name}"
}

# 역할과 정책 연결. ID 는 <역할 이름>/<정책 ARN>
import {
  for_each = local.import_once

  to = aws_iam_role_policy_attachment.eks_cluster
  id = "${local.namespace}-iamrole-${local.eks_cluster_role.name}/${local.eks_cluster_role.policy_arn}"
}

import {
  for_each = local.import_once

  to = aws_iam_role_policy_attachment.eks_node_0
  id = "${local.namespace}-iamrole-${local.eks_node_role.name}/${local.eks_node_role.policy_arns[0]}"
}

import {
  for_each = local.import_once

  to = aws_iam_role_policy_attachment.eks_node_1
  id = "${local.namespace}-iamrole-${local.eks_node_role.name}/${local.eks_node_role.policy_arns[1]}"
}

import {
  for_each = local.import_once

  to = aws_iam_role_policy_attachment.eks_node_2
  id = "${local.namespace}-iamrole-${local.eks_node_role.name}/${local.eks_node_role.policy_arns[2]}"
}

import {
  for_each = local.import_once

  to = aws_iam_role_policy_attachment.eks_node_3
  id = "${local.namespace}-iamrole-${local.eks_node_role.name}/${local.eks_node_role.policy_arns[3]}"
}

import {
  for_each = local.import_once

  to = aws_iam_role_policy_attachment.lbc
  id = "${local.namespace}-iamrole-${local.lbc_role.name}/${local.import_policy_arn.lbc}"
}

import {
  for_each = local.import_once

  to = aws_iam_role_policy_attachment.cloudwatch_agent
  id = "${local.namespace}-iamrole-${local.cloudwatch_agent_role.name}/${local.cloudwatch_agent_role.policy_arn}"
}

import {
  for_each = local.import_once

  to = aws_iam_role_policy_attachment.backup_0
  id = "${local.namespace}-iamrole-${local.backup_role.name}/${local.backup_role.policy_arns[0]}"
}

import {
  for_each = local.import_once

  to = aws_iam_role_policy_attachment.backup_1
  id = "${local.namespace}-iamrole-${local.backup_role.name}/${local.backup_role.policy_arns[1]}"
}

import {
  for_each = local.import_once

  to = aws_iam_role_policy_attachment.backup_2
  id = "${local.namespace}-iamrole-${local.backup_role.name}/${local.backup_role.policy_arns[2]}"
}

import {
  for_each = local.import_once

  to = aws_iam_role_policy_attachment.backup_3
  id = "${local.namespace}-iamrole-${local.backup_role.name}/${local.backup_role.policy_arns[3]}"
}

import {
  for_each = local.import_once

  to = aws_iam_role_policy_attachment.github_actions
  id = "${local.namespace}-iamrole-${local.github_actions_role.name}/${local.import_policy_arn.github_actions}"
}
