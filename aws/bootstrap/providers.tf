# 이 폴더는 상태 버킷 자체를 만들므로 backend 블록을 두지 않는다 (로컬 상태)
terraform {
  required_version = ">= 1.14.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

# 자격 증명: aws configure export-credentials --profile terraform-apply --format powershell | Invoke-Expression
provider "aws" {
  region = local.region

  default_tags {
    tags = {
      Organization = local.org
      Project      = local.project
      Owner        = local.owner
      ManagedBy    = "Terraform"
    }
  }
}