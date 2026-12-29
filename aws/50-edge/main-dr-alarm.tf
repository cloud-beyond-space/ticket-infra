#
# DR 복제 감시 경보 4개 (DR-171, B안). AKS의 dr-monitor가 버지니아 DR/Test에 올리는 지표를 본다
# 이름은 {namespace}-alarm-dr- 로 시작해야 한다. dr/monitor/alarms.sh 가 이 이름으로 찾아 전환 중에 알림을 끄고 켠다
# 지표가 올라오기 전에 만들면 monitor-missing 이 바로 울린다. dr-monitor가 돈 뒤 dr_monitor_alarm = true 로 켠다
#

# 지표 하나를 그대로 보는 경보: 복제 멈춤, 감시 멈춤
resource "aws_cloudwatch_metric_alarm" "dr_monitor" {
  for_each = var.dr_monitor_alarm ? local.dr_alarm.metric : {}
  provider = aws.virginia

  alarm_name        = "${local.namespace}-alarm-dr-${each.key}"
  alarm_description = each.value.description

  namespace   = local.dr_alarm.namespace
  metric_name = each.value.metric_name

  statistic           = each.value.statistic
  period              = local.dr_alarm.period
  evaluation_periods  = each.value.evaluation_periods
  datapoints_to_alarm = each.value.evaluation_periods
  comparison_operator = "LessThanThreshold"
  threshold           = each.value.threshold
  treat_missing_data  = each.value.treat_missing_data

  alarm_actions = [aws_sns_topic.region_down.arn]
  ok_actions    = [aws_sns_topic.region_down.arn]

  tags = {
    Name = "${local.namespace}-alarm-dr-${each.key}"
  }

  # 전환 중에는 alarms.sh 가 알림을 끈다. apply가 다시 켜지 않게 한다
  lifecycle {
    ignore_changes = [actions_enabled]
  }
}

# 복제 상태(r)가 있을 때만 값(x)을 보는 경보: 복제 지연, heartbeat 나이
# 복제 상태가 없으면 울리지 않고 monitor-missing 하나로 알린다
resource "aws_cloudwatch_metric_alarm" "dr_monitor_expression" {
  for_each = var.dr_monitor_alarm ? local.dr_alarm.expression : {}
  provider = aws.virginia

  alarm_name        = "${local.namespace}-alarm-dr-${each.key}"
  alarm_description = each.value.description

  evaluation_periods  = each.value.evaluation_periods
  datapoints_to_alarm = each.value.evaluation_periods
  comparison_operator = "GreaterThanThreshold"
  threshold           = each.value.threshold
  treat_missing_data  = "notBreaching"

  metric_query {
    id = "r"

    metric {
      namespace   = local.dr_alarm.namespace
      metric_name = "ReplicaRunning"
      stat        = "Minimum"
      period      = local.dr_alarm.period
    }
  }

  metric_query {
    id = "x"

    metric {
      namespace   = local.dr_alarm.namespace
      metric_name = each.value.metric_name
      stat        = "Maximum"
      period      = local.dr_alarm.period
    }
  }

  metric_query {
    id          = "value"
    expression  = "IF(r >= 0, x)"
    label       = each.value.metric_name
    return_data = true
  }

  alarm_actions = [aws_sns_topic.region_down.arn]
  ok_actions    = [aws_sns_topic.region_down.arn]

  tags = {
    Name = "${local.namespace}-alarm-dr-${each.key}"
  }

  # 전환 중에는 alarms.sh 가 알림을 끈다. apply가 다시 켜지 않게 한다
  lifecycle {
    ignore_changes = [actions_enabled]
  }
}

#
# Route 53 Gate 상태 확인 경보 (DR-171 05 문서). dr_switch 를 넣어 Gate가 생겼을 때만 만든다
# 알림은 꺼 두고 화면에서 상태만 본다
#
resource "aws_cloudwatch_metric_alarm" "aws_gate" {
  count    = length(aws_route53_health_check.aws_gate)
  provider = aws.virginia

  alarm_name        = "ticket-dr-alarm-aws-gate"
  alarm_description = "Route 53 Gate(원본 + 스위치) 상태 확인 실패"
  actions_enabled   = false

  namespace   = "AWS/Route53"
  metric_name = "HealthCheckStatus"
  dimensions = {
    HealthCheckId = aws_route53_health_check.aws_gate[0].id
  }

  statistic           = "Minimum"
  period              = 60
  evaluation_periods  = 3
  datapoints_to_alarm = 3
  comparison_operator = "LessThanThreshold"
  threshold           = 1
  treat_missing_data  = "missing"

  alarm_actions = [aws_sns_topic.region_down.arn]
  ok_actions    = [aws_sns_topic.region_down.arn]

  tags = {
    Name = "ticket-dr-alarm-aws-gate"
  }
}