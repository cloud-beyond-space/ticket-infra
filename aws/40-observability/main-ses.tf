# 메일 발송용 이메일 인증. apply 후 인증 메일의 링크를 눌러야 Verified가 된다
# 샌드박스 상태에서는 인증된 주소끼리만 보낼 수 있다
resource "aws_sesv2_email_identity" "this" {
  email_identity = local.ses.email

  tags = {
    Name = "${local.namespace}-ses-email"
  }
}
# SES 발송 평판 경보 (DR-171 05 문서). 지표가 없을 때는 정상으로 본다
resource "aws_cloudwatch_metric_alarm" "ses" {
  for_each = local.ses_alarm

  alarm_name        = "ticket-ops-alarm-ses-${each.key}"
  alarm_description = each.value.description

  namespace   = "AWS/SES"
  metric_name = each.value.metric_name

  statistic           = "Average"
  period              = 300
  evaluation_periods  = 1
  datapoints_to_alarm = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = each.value.threshold
  treat_missing_data  = "notBreaching"

  alarm_actions = [aws_sns_topic.alert.arn]
  ok_actions    = [aws_sns_topic.alert.arn]

  tags = {
    Name = "ticket-ops-alarm-ses-${each.key}"
  }
}