# Route 53 상태 확인 지표는 버지니아 CloudWatch에만 기록된다. 알림도 그 리전에서 보낸다.
# 이 알림이 "DR 선언"의 출발점이다. 받은 시각이 RTO 측정의 감지 시각이 된다

# 알림 주제 (ticket-alarm-dr). 모니터링 담당이 AWS에서 만들고 구독을 관리한다. 여기서는 이름으로 읽기만 한다
data "aws_sns_topic" "region_down" {
  provider = aws.virginia
  name     = "ticket-alarm-dr"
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

  alarm_actions = [data.aws_sns_topic.region_down.arn]
  ok_actions    = [data.aws_sns_topic.region_down.arn]

  tags = {
    Name = "${local.namespace}-alarm-region-down"
  }
}
