#
# AWS Load Balancer Controller ↔ 00-iam의 lbc 역할
#
resource "aws_eks_pod_identity_association" "lbc" {
  cluster_name = aws_eks_cluster.this.name

  namespace       = local.pod_identity.lbc.namespace
  service_account = local.pod_identity.lbc.service_account
  role_arn        = local.pod_identity.lbc.role_arn
}

#
# backend 파드 ↔ 비밀값(ticketing/eks/backend) 읽기 역할
# 20-data의 비밀값 ARN이 필요해서 00-iam이 아니라 여기서 만든다 (의존 방향 유지)
#
resource "aws_iam_role" "backend_secrets" {
  name = "${local.namespace}-iamrole-${local.iamrole.name}"

  assume_role_policy   = local.iamrole.assume_role_policy
  permissions_boundary = local.permissions_boundary

  tags = {
    Name = "${local.namespace}-iamrole-${local.iamrole.name}"
  }
}

resource "aws_iam_role_policy" "backend_secrets" {
  name = "read-backend-secret"
  role = aws_iam_role.backend_secrets.id

  policy = local.iamrole.policy
}

resource "aws_eks_pod_identity_association" "backend" {
  cluster_name = aws_eks_cluster.this.name

  namespace       = local.pod_identity.backend.namespace
  service_account = local.pod_identity.backend.service_account
  role_arn        = aws_iam_role.backend_secrets.arn
}

#
# DR 감시 작업(dr-monitor) 파드 ↔ CloudWatch 지표 올리기 역할
# dr/monitor/dr-monitor.yaml 이 복제 상태 · heartbeat 지표를 DR/Test 이름 공간에 올린다. 그 이름 공간에만 쓸 수 있다
#
data "aws_iam_policy_document" "dr_monitor_put_metric" {
  statement {
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"] # PutMetricData 는 리소스를 지정할 수 없다. 이름 공간 조건으로 좁힌다

    condition {
      test     = "StringEquals"
      variable = "cloudwatch:namespace"
      values   = [local.pod_identity.dr_monitor.metric_namespace]
    }
  }
}

resource "aws_iam_role" "dr_monitor" {
  name = "${local.namespace}-iamrole-dr-monitor"

  assume_role_policy   = data.aws_iam_policy_document.eks_pod_identity_assume_role.json
  permissions_boundary = local.permissions_boundary

  tags = {
    Name = "${local.namespace}-iamrole-dr-monitor"
  }
}

resource "aws_iam_role_policy" "dr_monitor" {
  name = "put-dr-metric"
  role = aws_iam_role.dr_monitor.id

  policy = data.aws_iam_policy_document.dr_monitor_put_metric.json
}

resource "aws_eks_pod_identity_association" "dr_monitor" {
  cluster_name = aws_eks_cluster.this.name

  namespace       = local.pod_identity.dr_monitor.namespace
  service_account = local.pod_identity.dr_monitor.service_account
  role_arn        = aws_iam_role.dr_monitor.arn
}
