#
# DR 감시 작업(dr-monitor) AKS 판의 AWS 권한 (B안, 12-29)
#   AKS 파드(dr-diag/dr-monitor) 의 서비스 계정 토큰(AKS OIDC 발급자) → 이 IAM 역할 → us-east-1 CloudWatch DR/Test 에 지표 올리기
#   매니페스트: dr/monitor/dr-monitor-aks.yaml, 설치: MONITOR_TARGET=aks dr/monitor/monitor.sh setup
#   monitor_enabled = false 가 기본이다. EKS 판(aws/30-compute Pod Identity 역할)은 건드리지 않는다
#
# DR 실행 VM 쪽 Entra ID 발급자와 다른 발급자다(AKS 클러스터 고유 주소). 그래서 OIDC 공급자를 하나 더 만든다

resource "aws_iam_openid_connect_provider" "aks" {
  count = var.monitor_enabled ? 1 : 0

  url            = var.aks_oidc_issuer_url
  client_id_list = ["sts.amazonaws.com"]

  tags = {
    Name = "${local.namespace}-oidc-aks"
  }

  lifecycle {
    precondition {
      condition     = startswith(var.aks_oidc_issuer_url, "https://")
      error_message = "aks_oidc_issuer_url 을 채운다: az aks show -g <rg> -n <aks> --query oidcIssuerProfile.issuerUrl -o tsv"
    }
  }
}

locals {
  # IAM 이 저장한 발급자 주소(https:// 뺀 값)가 신뢰 조건 키의 앞부분이다. 끝의 / 처리를 IAM 에 맡기려고 리소스 값을 쓴다
  aks_issuer_key = try(aws_iam_openid_connect_provider.aks[0].url, trimprefix(var.aks_oidc_issuer_url, "https://"))
}

data "aws_iam_policy_document" "monitor_assume" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [try(aws_iam_openid_connect_provider.aks[0].arn, "arn:aws:iam::${local.account_id}:oidc-provider/${local.aks_issuer_key}")]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.aks_issuer_key}:aud"
      values   = ["sts.amazonaws.com"]
    }

    # dr-diag 네임스페이스의 dr-monitor 서비스 계정만
    condition {
      test     = "StringEquals"
      variable = "${local.aks_issuer_key}:sub"
      values   = ["system:serviceaccount:dr-diag:dr-monitor"]
    }
  }
}

data "aws_iam_policy_document" "monitor" {
  statement {
    sid       = "PutDrMetric"
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "cloudwatch:namespace"
      values   = ["DR/Test"]
    }

    # 올리는 리전은 us-east-1 하나
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = ["us-east-1"]
    }
  }
}

resource "aws_iam_role" "monitor" {
  count = var.monitor_enabled ? 1 : 0

  name                 = "${local.namespace}-iamrole-dr-monitor-aks"
  assume_role_policy   = data.aws_iam_policy_document.monitor_assume.json
  permissions_boundary = var.permissions_boundary_arn # 팀 규칙. us-east-1 을 막으면 README '권한 경계'
  max_session_duration = 3600

  tags = {
    Name = "${local.namespace}-iamrole-dr-monitor-aks"
  }

  depends_on = [aws_iam_openid_connect_provider.aks]
}

resource "aws_iam_role_policy" "monitor" {
  count = var.monitor_enabled ? 1 : 0

  name   = "dr-monitor-put-metric"
  role   = aws_iam_role.monitor[0].id
  policy = data.aws_iam_policy_document.monitor.json
}
