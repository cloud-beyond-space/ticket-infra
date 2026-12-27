# Route 53 상태 확인 지표는 버지니아 CloudWatch에만 기록된다. 알림도 그 리전에서 보낸다.
# 이 알림이 "DR 선언"의 출발점이다. 받은 시각이 RTO 측정의 감지 시각이 된다

# 알림 주제 (ticket-alarm-dr). 40-observability 가 만든다. 여기서는 이름으로 읽기만 한다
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

# AWS Gate(원본 그리고 스위치) 상태 경보. 콘솔로 만들던 것을 코드로 옮겼다(2026-12-27)
# region-down 과 같은 주제로 보내지만 통지는 꺼 둔다(훈련에서 스위치를 DENY 로 바꾸면 늘 울리기 때문). 감시 화면에서 상태만 본다
resource "aws_cloudwatch_metric_alarm" "aws_gate" {
  count    = length(aws_route53_health_check.aws_gate)
  provider = aws.virginia

  alarm_name        = "ticket-dr-alarm-aws-gate"
  alarm_description = file("${path.module}/text/aws-gate.md")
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

  alarm_actions = [data.aws_sns_topic.region_down.arn]
}
