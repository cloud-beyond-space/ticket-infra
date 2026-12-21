#
# EKS 클러스터 역할
#
resource "aws_iam_role" "eks_cluster" {
  name = "${local.namespace}-iamrole-${local.eks_cluster_role.name}"

  assume_role_policy   = local.eks_cluster_role.assume_role_policy
  permissions_boundary = local.permissions_boundary

  tags = {
    Name = "${local.namespace}-iamrole-${local.eks_cluster_role.name}"
  }
}

resource "aws_iam_role_policy_attachment" "eks_cluster" {
  role       = aws_iam_role.eks_cluster.name
  policy_arn = local.eks_cluster_role.policy_arn
}

#
# EKS 노드 역할 (Managed Node Group)
#
resource "aws_iam_role" "eks_node" {
  name = "${local.namespace}-iamrole-${local.eks_node_role.name}"

  assume_role_policy   = local.eks_node_role.assume_role_policy
  permissions_boundary = local.permissions_boundary

  tags = {
    Name = "${local.namespace}-iamrole-${local.eks_node_role.name}"
  }
}

resource "aws_iam_role_policy_attachment" "eks_node_0" {
  role       = aws_iam_role.eks_node.name
  policy_arn = local.eks_node_role.policy_arns[0]
}

resource "aws_iam_role_policy_attachment" "eks_node_1" {
  role       = aws_iam_role.eks_node.name
  policy_arn = local.eks_node_role.policy_arns[1]
}

resource "aws_iam_role_policy_attachment" "eks_node_2" {
  role       = aws_iam_role.eks_node.name
  policy_arn = local.eks_node_role.policy_arns[2]
}

resource "aws_iam_role_policy_attachment" "eks_node_3" {
  role       = aws_iam_role.eks_node.name
  policy_arn = local.eks_node_role.policy_arns[3]
}
