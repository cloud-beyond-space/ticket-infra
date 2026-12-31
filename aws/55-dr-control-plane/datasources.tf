data "aws_caller_identity" "current" {}

data "aws_eks_cluster" "main" {
  name = local.eks_name
}

data "terraform_remote_state" "network" {
  backend = "s3"

  config = {
    bucket = "overtheuniverse-ticketservice-tfstate"
    key    = "aws/10-network/terraform.tfstate"
    region = "ap-northeast-2"
  }
}

data "terraform_remote_state" "data_layer" {
  backend = "s3"

  config = {
    bucket = "overtheuniverse-ticketservice-tfstate"
    key    = "aws/20-data/terraform.tfstate"
    region = "ap-northeast-2"
  }
}

data "terraform_remote_state" "compute" {
  backend = "s3"

  config = {
    bucket = "overtheuniverse-ticketservice-tfstate"
    key    = "aws/30-compute/terraform.tfstate"
    region = "ap-northeast-2"
  }
}

data "terraform_remote_state" "edge" {
  backend = "s3"

  config = {
    bucket = "overtheuniverse-ticketservice-tfstate"
    key    = "aws/50-edge/terraform.tfstate"
    region = "ap-northeast-2"
  }
}

# inject.sh 가 규칙을 넣는 NACL: public(ALB) · db(RDS) 서브넷에 연결된 것
# 서브넷이 기본 NACL 하나를 같이 쓰면 하나, 서브넷 종류별로 나눴으면 둘이 나온다
data "aws_network_acls" "fault_injection" {
  vpc_id = data.terraform_remote_state.network.outputs.vpc["main"].id

  filter {
    name = "association.subnet-id"
    values = [
      for name, subnet in data.terraform_remote_state.network.outputs.subnet : subnet.id
      if startswith(name, "public-") || startswith(name, "db-")
    ]
  }
}

# 신뢰 정책: 이 VM 관리 ID 의 토큰만 받는다
data "aws_iam_policy_document" "assume" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = ["arn:aws:iam::${local.account_id}:oidc-provider/${local.entra_issuer}"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.entra_issuer}:aud"
      values   = local.audiences
    }

    condition {
      test     = "StringEquals"
      variable = "${local.entra_issuer}:sub"
      values   = [var.identity_principal_id]
    }
  }
}

# 권한: 노션 "dr-control-plane 실행 권한 (AWS · Azure)" 2장. 쓰기는 범위를 좁히고, 읽기는 리소스 단위 제한이 안 되는 것만 *
data "aws_iam_policy_document" "dr" {
  statement {
    sid       = "EksKubeconfig"
    actions   = ["eks:DescribeCluster"]
    resources = ["arn:aws:eks:${local.region}:${local.account_id}:cluster/${local.eks_name}"]
  }

  statement {
    sid = "ReadOnlyDescribe"
    actions = [
      # 판단 · 점검: 리전 범위, VPN, 복귀 경로, ALB 대상
      "ec2:DescribeNetworkAcls",
      "ec2:DescribeSubnets",
      "ec2:DescribeVpcs",
      "ec2:DescribeVpnConnections",
      "ec2:DescribeSecurityGroupRules",
      "elasticloadbalancing:DescribeLoadBalancers",
      "elasticloadbalancing:DescribeTargetGroups",
      "elasticloadbalancing:DescribeTargetHealth",
      # 판단 4번 · 점검: RDS 상태와 이벤트
      "rds:DescribeDBInstances",
      "rds:DescribeEvents",
      "rds:DescribeDBSnapshots",
      # 판단 · 변경 확인 (us-east-1 의 Route 53 지표 · 경보 포함)
      "cloudwatch:GetMetricStatistics",
      "cloudwatch:GetMetricData",
      "cloudwatch:ListMetrics",
      "cloudwatch:DescribeAlarms",
      "cloudwatch:DescribeAlarmHistory",
      # 판단 2번 "직전 변경 없나"
      "cloudtrail:LookupEvents",
      "logs:FilterLogEvents",
      "logs:StartQuery",
      "logs:GetQueryResults",
      "events:ListRules",
      "lambda:ListFunctions",
    ]
    resources = ["*"]
  }

  # 설정 파일 자동 채우기(dr/control-plane/gen-env.py): 이 세 state 의 outputs 만 읽는다
  # 20-data 는 비밀이 들어 있어 읽지 않는다(RDS 는 API 로 찾는다)
  statement {
    sid     = "TfStateOutputs"
    actions = ["s3:GetObject"]
    resources = [
      for k in ["10-network", "30-compute", "50-edge"] :
      "arn:aws:s3:::overtheuniverse-ticketservice-tfstate/aws/${k}/terraform.tfstate"
    ]
  }

  statement {
    sid       = "Route53HealthCheck"
    actions   = ["route53:GetHealthCheck", "route53:GetHealthCheckStatus"]
    resources = [for id in local.health_ids : "arn:aws:route53:::healthcheck/${id}"]
  }

  statement {
    sid       = "PhaseMetric"
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "cloudwatch:namespace"
      values   = ["DR/Test"]
    }
  }

  # 복귀 느린 길(RDS 에만 있는 거래가 있을 때)과 백업 전략 복귀의 RDS 스냅샷
  statement {
    sid     = "RdsSnapshot"
    actions = ["rds:CreateDBSnapshot", "rds:AddTagsToResource"]
    resources = [
      "arn:aws:rds:${local.region}:${local.account_id}:db:${local.rds_id}",
      "arn:aws:rds:${local.region}:${local.account_id}:snapshot:*",
    ]
  }

  # DR 계정 비밀번호(dr_probe, dr_dump, 복제 계정)와 rds-toolbox 가 쓰는 RDS 관리자 비밀
  statement {
    sid     = "DrSecrets"
    actions = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    resources = [
      "${local.secret_arn_prefix}*",
      local.rds.master_user_secret_arn,
    ]
  }

  # 전환 · 복귀 때 DR 복제 경보 알림 끄기 · 켜기 (dr/monitor/alarms.sh). 리전 장애 경보 등 다른 경보는 이름이 달라 못 건드린다
  statement {
    sid       = "DrAlarmActions"
    actions   = ["cloudwatch:DisableAlarmActions", "cloudwatch:EnableAlarmActions"]
    resources = ["arn:aws:cloudwatch:us-east-1:${local.account_id}:alarm:${var.dr_alarm_prefix}*"]
  }

  dynamic "statement" {
    for_each = var.allow_fault_injection ? [1] : []

    content {
      sid       = "FaultInjectionNacl"
      actions   = ["ec2:CreateNetworkAclEntry", "ec2:DeleteNetworkAclEntry", "ec2:ReplaceNetworkAclEntry"]
      resources = [for id in data.aws_network_acls.fault_injection.ids : "arn:aws:ec2:${local.region}:${local.account_id}:network-acl/${id}"]
    }
  }
}
