# 메일 발송용 이메일 인증. apply 후 인증 메일의 링크를 눌러야 Verified가 된다
# 샌드박스 상태에서는 인증된 주소끼리만 보낼 수 있다
resource "aws_sesv2_email_identity" "this" {
  email_identity = local.ses.email

  tags = {
    Name = "${local.namespace}-ses-email"
  }
}

# SES 계정 평판 경보. 콘솔로 만들던 것을 코드로 옮겼다(2026-12-27)
# 설명 글은 1024바이트를 넘으면 안 된다. 콘솔의 글에서 "알림 채널" 문단을 뺐다
resource "aws_cloudwatch_metric_alarm" "ses_reputation" {
  for_each = {
    bounce    = { metric = "Reputation.BounceRate", threshold = 0.05 }     # 반송률 5%
    complaint = { metric = "Reputation.ComplaintRate", threshold = 0.001 } # 스팸 신고율 0.1%
  }

  alarm_name        = "ticket-ops-alarm-ses-${each.key}"
  alarm_description = file("${path.module}/text/ses-${each.key}.md")

  namespace   = "AWS/SES"
  metric_name = each.value.metric
  statistic   = "Average"
  period      = 300

  evaluation_periods  = 1
  datapoints_to_alarm = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = each.value.threshold
  treat_missing_data  = "notBreaching"

  alarm_actions = [aws_sns_topic.alert.arn]
  ok_actions    = [aws_sns_topic.alert.arn]
}
