# 팀 정책 team-terraform-apply를 관리한다
# terraform-apply 역할은 이 정책을 고칠 수 없게 막혀 있어 관리자 계정으로 직접 적용한다. CI로 돌리지 않는다
# 상태 버킷보다 먼저 적용할 수 있게 backend 블록을 두지 않는다 (로컬 상태)
terraform {
  required_version = ">= 1.14.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

# 자격 증명(관리자 계정): aws login 뒤 aws configure export-credentials --format powershell | Invoke-Expression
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
