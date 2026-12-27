# 경보 → Jira 이슈. 콘솔로 만들던 것을 코드로 옮겼다(2026-12-27)
#   SNS(서울 ticket-alarm-ops, 버지니아 ticket-alarm-dr) → Lambda → Jira REST API
# 비밀 값은 코드에 없다. apply 뒤 콘솔에서 Secrets Manager 의 ticket-dr/jira-api 에 아래 JSON 을 넣는다
#   {"base_url": "https://<사이트>.atlassian.net", "email": "<Jira 계정 메일>", "api_token": "<API 토큰>"}

resource "aws_secretsmanager_secret" "jira" {
  name                    = local.jira.secret_name
  recovery_window_in_days = 0 # 전체 삭제 뒤 같은 이름으로 바로 다시 만들 수 있게 한다
}

# 보내지 못한 알림이 쌓이는 곳
resource "aws_sqs_queue" "jira_dlq" {
  name                      = local.jira.dlq_name
  message_retention_seconds = 345600  # 4일
  max_message_size          = 1048576 # 1MB
  sqs_managed_sse_enabled   = true
}

data "aws_iam_policy_document" "jira_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "jira" {
  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.jira.arn]
  }

  statement {
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.jira_dlq.arn]
  }

  statement {
    actions   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["arn:aws:logs:${local.region}:${data.aws_caller_identity.current.account_id}:*"]
  }
}

resource "aws_iam_role" "jira" {
  name               = "${local.jira.function_name}-role"
  assume_role_policy = data.aws_iam_policy_document.jira_assume.json
}

resource "aws_iam_role_policy" "jira" {
  name   = "${local.jira.function_name}-policy"
  role   = aws_iam_role.jira.id
  policy = data.aws_iam_policy_document.jira.json
}

data "archive_file" "jira" {
  type        = "zip"
  source_file = "${path.module}/src/jira-notifier/lambda_function.py"
  output_path = "${path.module}/.terraform/jira-notifier.zip"
}

resource "aws_lambda_function" "jira" {
  function_name = local.jira.function_name
  role          = aws_iam_role.jira.arn
  runtime       = "python3.12"
  handler       = "lambda_function.lambda_handler"
  timeout       = 15
  memory_size   = 128

  filename         = data.archive_file.jira.output_path
  source_code_hash = data.archive_file.jira.output_base64sha256

  environment {
    variables = {
      JIRA_SECRET_ARN  = aws_secretsmanager_secret.jira.arn
      JIRA_PROJECT_KEY = local.jira.project_key
      JIRA_ISSUE_TYPE  = local.jira.issue_type
      TRANSITION_ON_OK = "false"
    }
  }
}

# 실패하면 두 번 더 시도하고, 그래도 안 되면 대기열에 남긴다
resource "aws_lambda_function_event_invoke_config" "jira" {
  function_name          = aws_lambda_function.jira.function_name
  maximum_retry_attempts = 2

  destination_config {
    on_failure {
      destination = aws_sqs_queue.jira_dlq.arn
    }
  }
}

resource "aws_lambda_permission" "jira_ops" {
  statement_id  = "allow-sns-ticket-alarm-ops"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.jira.function_name
  principal     = "sns.amazonaws.com"
  source_arn    = aws_sns_topic.alert.arn
}

resource "aws_sns_topic_subscription" "jira_ops" {
  topic_arn = aws_sns_topic.alert.arn
  protocol  = "lambda"
  endpoint  = aws_lambda_function.jira.arn

  depends_on = [aws_lambda_permission.jira_ops]
}

# 리전 장애 경보(버지니아)도 Jira 로 보낸다. 콘솔 구성에는 없던 연결이다(메일만 가고 있었다)
resource "aws_lambda_permission" "jira_dr" {
  statement_id  = "allow-sns-ticket-alarm-dr"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.jira.function_name
  principal     = "sns.amazonaws.com"
  source_arn    = aws_sns_topic.dr.arn
}

resource "aws_sns_topic_subscription" "jira_dr" {
  provider = aws.virginia

  topic_arn = aws_sns_topic.dr.arn
  protocol  = "lambda"
  endpoint  = aws_lambda_function.jira.arn

  depends_on = [aws_lambda_permission.jira_dr]
}
