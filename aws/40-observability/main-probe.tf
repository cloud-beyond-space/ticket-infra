# 교차 감시(EKS → AKS) 지표와 경보. 필터와 누락 경보는 콘솔로 만들던 것을 코드로 옮겼다(2026-12-27)
# 로그 그룹은 Container Insights(35-platform)가 만든다

# blackbox 가 "Probe failed" 를 남길 때마다 1 을 센다
resource "aws_cloudwatch_log_metric_filter" "probe" {
  for_each = toset(local.probe.checks)

  name           = "ticket-dr-eks-to-aks-${each.key}"
  log_group_name = local.probe.log_group
  pattern        = "{ $.kubernetes.namespace_name = \"monitoring\" && $.kubernetes.pod_name = \"ticket-warm-monitor-*\" && $.kubernetes.container_name = \"blackbox\" && $.log = \"*Probe failed*module=${each.key} *\" }"

  metric_transformation {
    name          = "${each.key}Failures"
    namespace     = local.probe.namespace
    value         = "1"
    default_value = "0"
    unit          = "Count"
  }
}

# 지표가 5분 동안 아예 없을 때(감시 Pod 가 멈춤). 평시 AKS backend 가 0 개라 통지는 꺼 둔다
# 실패 건수 경보는 main-alarm.tf 의 eks_to_aks_failures 다
resource "aws_cloudwatch_metric_alarm" "probe_missing" {
  for_each = toset(local.probe.checks)

  alarm_name          = "ticket-dr-eks-to-aks-${each.key}"
  alarm_description   = "Standby: AKS backend desired 0. Only missing failure-counter samples for 5 minutes. OK does not prove probe success. Manual activate required. /${each.key}"
  actions_enabled     = false
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 1
  evaluation_periods  = 5
  datapoints_to_alarm = 5
  treat_missing_data  = "breaching"

  metric_query {
    id = "f"

    metric {
      namespace   = local.probe.namespace
      metric_name = "${each.key}Failures"
      period      = 60
      stat        = "Sum"
    }
  }

  metric_query {
    id          = "status"
    expression  = "IF(FILL(f,-1)<0,1,0)"
    return_data = true
  }

  alarm_actions = [aws_sns_topic.alert.arn]
  ok_actions    = [aws_sns_topic.alert.arn]

  tags = {
    Environment = "ops"
    Purpose     = "monitoring"
  }

  depends_on = [aws_cloudwatch_log_metric_filter.probe]
}
