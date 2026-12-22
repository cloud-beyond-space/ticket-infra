#
# 비밀 값이 바뀌면 → secret-sync
# Secrets Manager는 자체 이벤트가 없어 CloudTrail에 기록된 API 호출을 받는다 (계정의 감사 추적이 켜져 있어야 한다).
# 어떤 비밀 값인지는 함수가 접두사로 거른다
#
resource "aws_cloudwatch_event_rule" "secret_changed" {
  name        = "${local.namespace}-rule-secret-changed"
  description = "Secrets Manager 값 변경 → Key Vault 동기화"

  event_pattern = jsonencode({
    source        = ["aws.secretsmanager"]
    "detail-type" = ["AWS API Call via CloudTrail"]
    detail = {
      eventSource = ["secretsmanager.amazonaws.com"]
      eventName   = ["CreateSecret", "PutSecretValue", "UpdateSecret"]
    }
  })

  tags = {
    Name = "${local.namespace}-rule-secret-changed"
  }
}

resource "aws_cloudwatch_event_target" "secret_changed" {
  rule = aws_cloudwatch_event_rule.secret_changed.name
  arn  = aws_lambda_function.secret.arn
}

resource "aws_lambda_permission" "secret_changed" {
  statement_id  = "AllowEventBridgeSecretChanged"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.secret.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.secret_changed.arn
}

#
# 파일이 올라오거나 지워지면 → file-sync (20-data에서 버킷의 EventBridge 알림을 켜 두었다)
#
resource "aws_cloudwatch_event_rule" "file_changed" {
  name        = "${local.namespace}-rule-file-changed"
  description = "S3 객체 생성·삭제 → Blob Storage 동기화"

  event_pattern = jsonencode({
    source        = ["aws.s3"]
    "detail-type" = ["Object Created", "Object Deleted"]
    detail = {
      bucket = { name = [local.files_bucket.bucket] }
    }
  })

  tags = {
    Name = "${local.namespace}-rule-file-changed"
  }
}

resource "aws_cloudwatch_event_target" "file_changed" {
  rule = aws_cloudwatch_event_rule.file_changed.name
  arn  = aws_lambda_function.file.arn
}

resource "aws_lambda_permission" "file_changed" {
  statement_id  = "AllowEventBridgeFileChanged"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.file.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.file_changed.arn
}

#
# 보정: 하루 한 번 양쪽을 비교해 빠진 것을 맞춘다 (이벤트를 놓쳤거나 VPN이 끊겼던 동안의 변경)
#
resource "aws_cloudwatch_event_rule" "reconcile" {
  name                = "${local.namespace}-rule-sync-reconcile"
  description         = "동기화 보정 (하루 1회)"
  schedule_expression = local.reconcile_schedule

  tags = {
    Name = "${local.namespace}-rule-sync-reconcile"
  }
}

resource "aws_cloudwatch_event_target" "reconcile_secret" {
  rule  = aws_cloudwatch_event_rule.reconcile.name
  arn   = aws_lambda_function.secret.arn
  input = jsonencode({ reconcile = true })
}

resource "aws_cloudwatch_event_target" "reconcile_file" {
  rule  = aws_cloudwatch_event_rule.reconcile.name
  arn   = aws_lambda_function.file.arn
  input = jsonencode({ reconcile = true })
}

resource "aws_lambda_permission" "reconcile_secret" {
  statement_id  = "AllowEventBridgeReconcile"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.secret.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.reconcile.arn
}

resource "aws_lambda_permission" "reconcile_file" {
  statement_id  = "AllowEventBridgeReconcile"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.file.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.reconcile.arn
}
