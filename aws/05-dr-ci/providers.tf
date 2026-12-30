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
    key          = "aws/05-dr-ci/terraform.tfstate"
    region       = "ap-northeast-2"
    encrypt      = true
    use_lockfile = true
  }
}

# 처음 한 번 AWS 담당이 apply 한다(이 역할을 CI 가 만들 수는 없다)
# 자격 증명: aws configure export-credentials --profile terraform-apply --format powershell | Invoke-Expression
provider "aws" {
  region = local.region

  default_tags {
    tags = local.default_tags
  }
}
