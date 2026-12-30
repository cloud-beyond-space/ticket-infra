#
# 경보 알림 주제 (ticket-alarm-ops)
# 이 스택의 RDS · Redis · ALB · 교차 감시 경보와 15-vpn 터널 경보가 이 주제로 알림을 보낸다
# 메일 구독은 apply 뒤 받는 사람이 확인 메일의 링크를 눌러야 시작된다
#
resource "aws_sns_topic" "alert" {
  name = local.sns.name

  tags = {
    Name = local.sns.name
  }
}

resource "aws_sns_topic_subscription" "alert" {
  for_each = toset(var.alert_emails)

  topic_arn = aws_sns_topic.alert.arn
  protocol  = "email"
  endpoint  = each.value
}

# Jira 구독. SNS가 Jira Automation 웹훅으로 알림을 보내면 Jira 규칙이 이슈를 만든다
# apply 뒤 SNS가 Jira로 보낸 구독 확인 주소(SubscribeURL)를 한 번 열어야 시작된다
resource "aws_sns_topic_subscription" "jira" {
  count = nonsensitive(var.jira_webhook_url != null) ? 1 : 0

  topic_arn = aws_sns_topic.alert.arn
  protocol  = "https"
  endpoint  = var.jira_webhook_url

  # SNS 기본값은 text/plain 이다. Jira가 본문을 JSON으로 읽도록 바꾼다
  delivery_policy = jsonencode({
    requestPolicy = {
      headerContentType = "application/json"
    }
  })
}