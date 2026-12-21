locals {
  org     = "OverTheUniverse"
  project = "TicketService"
  owner   = "HwangGyeongYoon"
  region  = "ap-northeast-2"

  namespace = lower("${local.org}-${local.project}")

  # 팀 규칙: Terraform으로 만드는 모든 IAM 역할에 권한 상한을 넣는다
  permissions_boundary = "arn:aws:iam::034456343414:policy/team-terraform-apply"

  eks_cluster_role = {
    name = "eks-cluster"

    assume_role_policy = data.aws_iam_policy_document.eks_cluster_assume_role.json
    policy_arn         = data.aws_iam_policy.eks_cluster.arn
  }

  eks_node_role = {
    name = "eks-node"

    assume_role_policy = data.aws_iam_policy_document.eks_node_assume_role.json
    policy_arns = [
      data.aws_iam_policy.eks_worker_node.arn,
      data.aws_iam_policy.eks_cni.arn,
      data.aws_iam_policy.ecr_read_only.arn,
      data.aws_iam_policy.ssm_core.arn, # 노드 접속은 SSH 대신 SSM
    ]
  }

  lbc_role = {
    name = "lbc" # AWS Load Balancer Controller

    assume_role_policy = data.aws_iam_policy_document.eks_pod_identity_assume_role.json
    policy_document    = file("${path.module}/policies/aws-load-balancer-controller.json") # 공식 저장소 iam_policy.json
  }

  cloudwatch_agent_role = {
    name = "cloudwatch-agent"

    assume_role_policy = data.aws_iam_policy_document.eks_pod_identity_assume_role.json
    policy_arn         = data.aws_iam_policy.cloudwatch_agent.arn
  }
}
