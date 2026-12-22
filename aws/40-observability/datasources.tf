data "aws_caller_identity" "current" {}

# EventBridge가 알림 주제에 메시지를 보낼 수 있게 허용 (CloudWatch 경보는 같은 계정이라 따로 허용하지 않아도 된다)
data "aws_iam_policy_document" "sns_alert" {
  statement {
    sid       = "AllowEventBridgePublish"
    actions   = ["sns:Publish"]
    effect    = "Allow"
    resources = [aws_sns_topic.alert.arn]

    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}
