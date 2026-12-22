resource "aws_sns_topic" "alert" {
  name = "${local.namespace}-sns-${local.sns.name}"

  tags = {
    Name = "${local.namespace}-sns-${local.sns.name}"
  }
}

resource "aws_sns_topic_subscription" "alert_email" {
  topic_arn = aws_sns_topic.alert.arn
  protocol  = "email"
  endpoint  = local.sns.email
}

resource "aws_sns_topic_policy" "alert" {
  arn    = aws_sns_topic.alert.arn
  policy = data.aws_iam_policy_document.sns_alert.json
}
