# EventBridge 규칙. 콘솔로 만들던 것을 코드로 옮겼다(2026-12-27)
#   - 경보 상태 변화와 RDS 이벤트를 로그 그룹에 남긴다 (훈련 뒤 시간표를 만들 때 쓴다. 저장 쿼리 9-1 · 4-1)
#   - RDS 장애 · 장애 조치 · 가용성 이벤트는 운영 알림 주제로도 보낸다

locals {
  db_arn = "arn:aws:rds:${local.region}:${data.aws_caller_identity.current.account_id}:db:${local.db_identifier}"
}

resource "aws_cloudwatch_log_group" "events" {
  name              = local.events_log_group
  retention_in_days = 7
}

data "aws_iam_policy_document" "events_log" {
  statement {
    sid       = "AllowEventBridgeWrite"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.events.arn}:*"]

    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com", "delivery.logs.amazonaws.com"]
    }
  }
}

resource "aws_cloudwatch_log_resource_policy" "events" {
  policy_name     = "${local.namespace}-logpolicy-dr-events"
  policy_document = data.aws_iam_policy_document.events_log.json
}

resource "aws_cloudwatch_event_rule" "alarm_state" {
  name        = "${local.namespace}-eventrule-alarm-state"
  description = "alarm state change to DR events log"

  event_pattern = jsonencode({
    source        = ["aws.cloudwatch"]
    "detail-type" = ["CloudWatch Alarm State Change"]
    detail        = { alarmName = [{ prefix = local.namespace }] }
  })
}

resource "aws_cloudwatch_event_target" "alarm_state" {
  rule      = aws_cloudwatch_event_rule.alarm_state.name
  target_id = "dr-events-log"
  arn       = aws_cloudwatch_log_group.events.arn
}

resource "aws_cloudwatch_event_rule" "rds" {
  name        = "${local.namespace}-eventrule-rds"
  description = "RDS ${local.db_identifier} 이벤트"

  event_pattern = jsonencode({
    source        = ["aws.rds"]
    "detail-type" = ["RDS DB Instance Event"]
    resources     = [local.db_arn]
  })
}

resource "aws_cloudwatch_event_target" "rds" {
  rule      = aws_cloudwatch_event_rule.rds.name
  target_id = "dr-events-log"
  arn       = aws_cloudwatch_log_group.events.arn
}

resource "aws_cloudwatch_event_rule" "rds_alert" {
  name        = "ticket-ops-eventrule-rds"
  description = "Monitor Ticket Service RDS failure, failover and availability events in AWS Seoul and send operational alerts via SNS."

  event_pattern = jsonencode({
    source        = ["aws.rds"]
    "detail-type" = ["RDS DB Instance Event"]
    resources     = [local.db_arn]
    detail        = { EventCategories = ["failure", "failover", "availability"] }
  })
}

# EventBridge 가 알림 주제에 올릴 때 쓰는 역할
data "aws_iam_policy_document" "events_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "events_sns" {
  statement {
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alert.arn]
  }
}

resource "aws_iam_role" "events_sns" {
  name               = "${local.namespace}-iamrole-events-sns"
  assume_role_policy = data.aws_iam_policy_document.events_assume.json
}

resource "aws_iam_role_policy" "events_sns" {
  name   = "publish-alert-topic"
  role   = aws_iam_role.events_sns.id
  policy = data.aws_iam_policy_document.events_sns.json
}

resource "aws_cloudwatch_event_target" "rds_alert" {
  rule      = aws_cloudwatch_event_rule.rds_alert.name
  target_id = "ops-alert-topic"
  arn       = aws_sns_topic.alert.arn
  role_arn  = aws_iam_role.events_sns.arn

  input_transformer {
    input_paths = {
      "category" = "$.detail.EventCategories[0]"
      "db"       = "$.detail.SourceIdentifier"
      "eventid"  = "$.detail.EventID"
      "message"  = "$.detail.Message"
      "region"   = "$.region"
      "time"     = "$.time"
    }

    input_template = "\"[OPS] Ticket Service RDS 이벤트 알림 | 리전: <region> | DB: <db> | 이벤트: <category> | 이벤트 ID: <eventid> | 발생 시간(UTC): <time> | 상세 내용: <message> | 조치: RDS 상태, Multi-AZ Failover, 애플리케이션 DB 연결 및 CloudWatch 로그 확인\""
  }
}
