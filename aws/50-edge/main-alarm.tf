# Route 53 상태 확인 지표는 버지니아 CloudWatch에만 기록된다. 알림도 그 리전에서 보낸다.
# 이 알림이 "DR 선언"의 출발점이다. 받은 시각이 RTO 측정의 감지 시각이 된다

# 알림 주제 (ticket-alarm-dr). 경보와 같은 버지니아에 만든다
resource "aws_sns_topic" "region_down" {
  provider = aws.virginia
  name     = "ticket-alarm-dr"

  tags = {
    Name = "ticket-alarm-dr"
  }
}

# 메일 구독. 주소마다 하나씩 만든다. apply 뒤 각 주소로 온 확인 메일의 링크를 눌러야 시작된다
resource "aws_sns_topic_subscription" "region_down" {
  for_each = toset(var.alert_emails)
  provider = aws.virginia

  topic_arn = aws_sns_topic.region_down.arn
  protocol  = "email"
  endpoint  = each.value
}

resource "aws_cloudwatch_metric_alarm" "region_down" {
  provider = aws.virginia

  alarm_name        = "${local.namespace}-alarm-region-down"
  alarm_description = "Route 53 상태 확인 실패: 서울 리전 서비스 주소에 접속할 수 없음. DNS가 Azure로 전환됨"

  namespace   = "AWS/Route53"
  metric_name = "HealthCheckStatus"
  dimensions = {
    HealthCheckId = aws_route53_health_check.origin.id
  }

  statistic           = "Minimum"
  period              = 60
  evaluation_periods  = 1
  datapoints_to_alarm = 1
  comparison_operator = "LessThanThreshold"
  threshold           = 1

  alarm_actions = [aws_sns_topic.region_down.arn]
  ok_actions    = [aws_sns_topic.region_down.arn]

  tags = {
    Name = "${local.namespace}-alarm-region-down"
  }
}

# Jira 구독 (버지니아). 서울을 거치지 않고 Jira Automation 웹훅으로 바로 보낸다
# apply 뒤 SNS가 Jira로 보낸 구독 확인 주소(SubscribeURL)를 한 번 열어야 시작된다
resource "aws_sns_topic_subscription" "jira" {
  count    = nonsensitive(var.jira_webhook_url != null) ? 1 : 0
  provider = aws.virginia

  topic_arn = aws_sns_topic.region_down.arn
  protocol  = "https"
  endpoint  = var.jira_webhook_url

  # SNS 기본값은 text/plain 이다. Jira가 본문을 JSON으로 읽도록 바꾼다
  delivery_policy = jsonencode({
    requestPolicy = {
      headerContentType = "application/json"
    }
  })
}