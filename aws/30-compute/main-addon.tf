#
# 노드보다 먼저 설치하는 애드온
#
resource "aws_eks_addon" "vpc_cni" {
  cluster_name = aws_eks_cluster.this.name
  addon_name   = local.addon.vpc_cni.name
}

resource "aws_eks_addon" "kube_proxy" {
  cluster_name = aws_eks_cluster.this.name
  addon_name   = local.addon.kube_proxy.name
}

resource "aws_eks_addon" "pod_identity_agent" {
  cluster_name = aws_eks_cluster.this.name
  addon_name   = local.addon.pod_identity_agent.name
}

#
# 노드가 있어야 뜨는 애드온 (파드로 실행된다)
#
resource "aws_eks_addon" "coredns" {
  cluster_name = aws_eks_cluster.this.name
  addon_name   = local.addon.coredns.name

  depends_on = [aws_eks_node_group.this]
}

resource "aws_eks_addon" "secrets_store_csi" {
  cluster_name = aws_eks_cluster.this.name
  addon_name   = local.addon.secrets_store_csi.name

  configuration_values = local.addon.secrets_store_csi.configuration_values

  depends_on = [aws_eks_node_group.this]
}

resource "aws_eks_addon" "cloudwatch_observability" {
  cluster_name = aws_eks_cluster.this.name
  addon_name   = local.cloudwatch_observability.name

  configuration_values = local.cloudwatch_observability.configuration_values

  pod_identity_association {
    role_arn        = local.cloudwatch_observability.role_arn
    service_account = local.cloudwatch_observability.service_account
  }

  depends_on = [aws_eks_node_group.this, aws_eks_addon.pod_identity_agent]
}

# HPA가 파드의 CPU 사용률을 읽는 곳. 없으면 HPA 대상 값이 <unknown>으로 나오고 자동 확장이 동작하지 않는다
resource "aws_eks_addon" "metrics_server" {
  cluster_name = aws_eks_cluster.this.name
  addon_name   = "metrics-server"

  depends_on = [aws_eks_node_group.this]
}
