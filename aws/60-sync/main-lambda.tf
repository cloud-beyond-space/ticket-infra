# 계속 실패한 호출을 모아 둔다 (기술 문서 5·6번 "실패 처리")
resource "aws_sqs_queue" "dlq" {
  name = "${local.namespace}-sqs-sync-dlq"

  message_retention_seconds = 1209600 # 14일
  sqs_managed_sse_enabled   = true

  tags = {
    Name = "${local.namespace}-sqs-sync-dlq"
  }
}

#
# 5-1. 비밀 값 AWS → Azure (Secrets Manager → Key Vault)
#
resource "aws_cloudwatch_log_group" "secret" {
  name              = "/aws/lambda/${local.namespace}-lambda-${local.lambda.secret.name}"
  retention_in_days = local.log_retention_in_days
}

resource "aws_lambda_function" "secret" {
  function_name = "${local.namespace}-lambda-${local.lambda.secret.name}"
  role          = aws_iam_role.sync.arn

  runtime          = local.lambda.runtime
  handler          = local.lambda.secret.handler
  filename         = data.archive_file.src.output_path
  source_code_hash = data.archive_file.src.output_base64sha256

  timeout     = local.lambda.timeout
  memory_size = local.lambda.memory_size

  # 구성도: 앱 서브넷(Zone A·B)의 Lambda
  vpc_config {
    subnet_ids         = local.app_subnet_ids
    security_group_ids = [aws_security_group.sync.id]
  }

  dead_letter_config {
    target_arn = aws_sqs_queue.dlq.arn
  }

  environment {
    variables = {
      AZURE_CREDENTIAL_SECRET = aws_secretsmanager_secret.azure_credential.name
      SHARED_SECRET_PREFIX    = local.shared_secret_prefix
      KEY_VAULT_NAME          = var.azure_key_vault_name
    }
  }

  depends_on = [aws_cloudwatch_log_group.secret, aws_iam_role_policy_attachment.sync_vpc_access]

  tags = {
    Name = "${local.namespace}-lambda-${local.lambda.secret.name}"
  }
}

#
# 6-1. 파일 AWS → Azure (S3 → Blob Storage)
#
resource "aws_cloudwatch_log_group" "file" {
  name              = "/aws/lambda/${local.namespace}-lambda-${local.lambda.file.name}"
  retention_in_days = local.log_retention_in_days
}

resource "aws_lambda_function" "file" {
  function_name = "${local.namespace}-lambda-${local.lambda.file.name}"
  role          = aws_iam_role.sync.arn

  runtime          = local.lambda.runtime
  handler          = local.lambda.file.handler
  filename         = data.archive_file.src.output_path
  source_code_hash = data.archive_file.src.output_base64sha256

  timeout     = local.lambda.timeout
  memory_size = local.lambda.memory_size

  vpc_config {
    subnet_ids         = local.app_subnet_ids
    security_group_ids = [aws_security_group.sync.id]
  }

  dead_letter_config {
    target_arn = aws_sqs_queue.dlq.arn
  }

  environment {
    variables = {
      AZURE_CREDENTIAL_SECRET = aws_secretsmanager_secret.azure_credential.name
      FILES_BUCKET            = local.files_bucket.bucket
      STORAGE_ACCOUNT_NAME    = var.azure_storage_account_name
      BLOB_CONTAINER          = var.azure_blob_container
    }
  }

  depends_on = [aws_cloudwatch_log_group.file, aws_iam_role_policy_attachment.sync_vpc_access]

  tags = {
    Name = "${local.namespace}-lambda-${local.lambda.file.name}"
  }
}
