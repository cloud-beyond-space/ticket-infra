output "lambda" {
  value = {
    (local.lambda.secret.name) = { name = aws_lambda_function.secret.function_name, arn = aws_lambda_function.secret.arn }
    (local.lambda.file.name)   = { name = aws_lambda_function.file.function_name, arn = aws_lambda_function.file.arn }
  }
}

output "dlq" {
  value = {
    url = aws_sqs_queue.dlq.url
    arn = aws_sqs_queue.dlq.arn
  }
}

output "azure_credential_secret" {
  value = aws_secretsmanager_secret.azure_credential.name
}
