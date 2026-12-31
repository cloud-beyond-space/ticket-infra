terraform {
  required_version = ">= 1.14.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.0"
    }
  }

  backend "s3" {
    bucket       = "overtheuniverse-ticketservice-tfstate"
    key          = "aws/55-dr-control-plane/terraform.tfstate"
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

# EKS 안 Role(dr/control-plane/eks-rbac.yaml)을 넣는다. 토큰은 apply 하는 사람의 AWS 자격 증명으로 그때그때 받는다
#   apply 하는 사람(AWS 담당)은 EKS 클러스터 관리자 access entry 가 있어야 한다
provider "kubernetes" {
  host                   = data.aws_eks_cluster.main.endpoint
  cluster_ca_certificate = base64decode(data.aws_eks_cluster.main.certificate_authority[0].data)

  exec {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "aws"
    args        = ["eks", "get-token", "--cluster-name", local.eks_name, "--region", local.region]
  }
}
