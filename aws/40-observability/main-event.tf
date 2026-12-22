# RDS 이벤트(장애 조치, 장애, 재부팅 등)를 EventBridge로 받아 알림 주제로 보낸다
resource "aws_cloudwatch_event_rule" "rds" {
  name        = "${local.namespace}-eventrule-rds"
  description = "RDS ${local.db_identifier} 이벤트"

  event_pattern = local.rds_event_pattern

  tags = {
    Name = "${local.namespace}-eventrule-rds"
  }
}

resource "aws_cloudwatch_event_target" "rds" {
  rule = aws_cloudwatch_event_rule.rds.name
  arn  = aws_sns_topic.alert.arn
}
