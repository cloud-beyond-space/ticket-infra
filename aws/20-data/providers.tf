terraform {
  required_version = ">= 1.14.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  backend "s3" {
    bucket       = "overtheuniverse-ticketservice-tfstate"
    key          = "aws/20-data/terraform.tfstate"
    region       = "ap-northeast-2"
    encrypt      = true
    use_lockfile = true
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
