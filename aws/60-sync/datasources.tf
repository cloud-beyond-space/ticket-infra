data "aws_caller_identity" "current" {}

data "terraform_remote_state" "network" {
  backend = "s3"

  config = {
    bucket = "overtheuniverse-ticketservice-tfstate"
    key    = "aws/10-network/terraform.tfstate"
    region = "ap-northeast-2"
  }
}

data "terraform_remote_state" "data_layer" {
  backend = "s3"

  config = {
    bucket = "overtheuniverse-ticketservice-tfstate"
    key    = "aws/20-data/terraform.tfstate"
    region = "ap-northeast-2"
  }
}

# 함수 코드 묶음. src 폴더가 바뀌면 다시 올라간다
data "archive_file" "src" {
  type        = "zip"
  source_dir  = "${path.module}/src"
  output_path = "${path.module}/.build/src.zip"
}

data "aws_iam_policy_document" "lambda_assume_role" {
  statement {
    actions = ["sts:AssumeRole"]
    effect  = "Allow"

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

# VPC 안에서 실행(네트워크 인터페이스 생성)하고 로그를 남기는 AWS 관리형 정책
data "aws_iam_policy" "lambda_vpc_access" {
  name = "AWSLambdaVPCAccessExecutionRole"
}

data "aws_iam_policy_document" "sync" {
  statement {
    sid       = "ListSecrets"
    actions   = ["secretsmanager:ListSecrets"]
    effect    = "Allow"
    resources = ["*"] # 목록 조회는 리소스를 좁힐 수 없다. 값은 아래 문장에 있는 것만 읽는다
  }

  statement {
    sid     = "ReadSharedSecretsAndAzureCredential"
    actions = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    effect  = "Allow"
    resources = [
      "arn:aws:secretsmanager:${local.region}:${local.account_id}:secret:${local.shared_secret_prefix}*",
      aws_secretsmanager_secret.azure_credential.arn,
    ]
  }

  statement {
    sid       = "ReadFiles"
    actions   = ["s3:GetObject", "s3:ListBucket"]
    effect    = "Allow"
    resources = [local.files_bucket.arn, "${local.files_bucket.arn}/*"]
  }

  statement {
    sid       = "SendToDeadLetterQueue"
    actions   = ["sqs:SendMessage"]
    effect    = "Allow"
    resources = [aws_sqs_queue.dlq.arn]
  }
}
