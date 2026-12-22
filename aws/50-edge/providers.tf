terraform {
  required_version = ">= 1.14.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  backend "s3" {
    bucket       = "overtheuniverse-ticketservice-tfstate"
    key          = "aws/50-edge/terraform.tfstate"
    region       = "ap-northeast-2"
    encrypt      = true
    use_lockfile = true
  }
}

# 자격 증명: aws configure export-credentials --profile terraform-apply --format powershell | Invoke-Expression
provider "aws" {
  region = local.region

  default_tags {
    tags = local.default_tags
  }
}

# CloudFront에 붙는 인증서와 Web ACL, Route 53 상태 확인 지표는 버지니아(us-east-1)에만 있다
provider "aws" {
  alias  = "virginia"
  region = "us-east-1"

  default_tags {
    tags = local.default_tags
  }
}
