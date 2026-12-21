# Route 53 상태 확인 지표는 버지니아 CloudWatch에만 기록된다. 알림도 그 리전에서 보낸다.
# 이 알림이 "DR 선언"의 출발점이다. 받은 시각이 RTO 측정의 감지 시각이 된다
resource "aws_sns_topic" "region_down" {
  provider = aws.virginia

  name = "${local.namespace}-sns-region-down"

  tags = {
    Name = "${local.namespace}-sns-region-down"
  }
}

resource "aws_sns_topic_subscription" "region_down_email" {
  provider = aws.virginia
  count    = var.alert_email == null ? 0 : 1

  topic_arn = aws_sns_topic.region_down.arn
  protocol  = "email"
  endpoint  = var.alert_email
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
  comparison_operator = "LessThanThreshold"
  threshold           = 1

  alarm_actions = [aws_sns_topic.region_down.arn]
  ok_actions    = [aws_sns_topic.region_down.arn]

  tags = {
    Name = "${local.namespace}-alarm-region-down"
  }
}
