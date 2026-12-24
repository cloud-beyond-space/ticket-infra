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