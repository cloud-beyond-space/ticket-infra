# 경보 알림 주제. 콘솔로 만들던 것을 코드로 옮겼다(2026-12-27)
#   ticket-alarm-ops (서울)   : 운영 경보. 15-vpn · 이 스택의 경보가 쓴다
#   ticket-alarm-dr  (버지니아): 리전 장애 경보. 50-edge 가 이름으로 읽는다
# 이 스택을 15-vpn · 50-edge 보다 먼저 apply 한다
resource "aws_sns_topic" "alert" {
  name         = local.sns.name
  display_name = "Ticket Operations"
}

resource "aws_sns_topic" "dr" {
  provider = aws.virginia

  name         = local.sns.dr_name
  display_name = "Ticket DR Alert"
}

# 메일 구독. 주소마다 확인 메일이 간다
resource "aws_sns_topic_subscription" "alert_email" {
  for_each = toset(var.alert_emails)

  topic_arn = aws_sns_topic.alert.arn
  protocol  = "email"
  endpoint  = each.value
}

resource "aws_sns_topic_subscription" "dr_email" {
  for_each = toset(var.alert_emails)
  provider = aws.virginia

  topic_arn = aws_sns_topic.dr.arn
  protocol  = "email"
  endpoint  = each.value
}
