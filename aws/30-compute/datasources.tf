# 아래 계층의 결과를 읽는다 (network → iam → data → compute, 한 방향)
data "terraform_remote_state" "network" {
  backend = "s3"

  config = {
    bucket = "overtheuniverse-ticketservice-tfstate"
    key    = "aws/10-network/terraform.tfstate"
    region = "ap-northeast-2"
  }
}

data "terraform_remote_state" "iam" {
  backend = "s3"

  config = {
    bucket = "overtheuniverse-ticketservice-tfstate"
    key    = "aws/00-iam/terraform.tfstate"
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

data "aws_caller_identity" "current" {}

# 백엔드 파드가 자기 비밀값 하나만 읽게 하는 정책 (EKS Pod Identity)
data "aws_iam_policy_document" "eks_pod_identity_assume_role" {
  statement {
    actions = ["sts:AssumeRole", "sts:TagSession"]
    effect  = "Allow"

    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "backend_secret_read" {
  statement {
    actions   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    effect    = "Allow"
    resources = [data.terraform_remote_state.data_layer.outputs.secret["backend"].arn]
  }
}

# 구성도 6장: Backend Pod가 S3에 파일을 저장 · 조회한다. files/ 아래만 허용하고 삭제 권한은 주지 않는다
data "aws_iam_policy_document" "backend_files" {
  statement {
    actions   = ["s3:ListBucket"]
    effect    = "Allow"
    resources = [data.terraform_remote_state.data_layer.outputs.s3["files"].arn]

    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["files/*"]
    }
  }

  statement {
    actions   = ["s3:GetObject", "s3:PutObject"]
    effect    = "Allow"
    resources = ["${data.terraform_remote_state.data_layer.outputs.s3["files"].arn}/files/*"]
  }
}