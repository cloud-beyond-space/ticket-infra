data "terraform_remote_state" "compute" {
  backend = "s3"

  config = {
    bucket = "overtheuniverse-ticketservice-tfstate"
    key    = "aws/30-compute/terraform.tfstate"
    region = "ap-northeast-2"
  }
}

data "aws_eks_cluster" "this" {
  name = local.cluster_name
}

# 앱 Application 에 넣을 값: RDS · Redis 주소(20-data), 원본 인증서(50-edge)
data "terraform_remote_state" "data" {
  backend = "s3"

  config = {
    bucket = "overtheuniverse-ticketservice-tfstate"
    key    = "aws/20-data/terraform.tfstate"
    region = "ap-northeast-2"
  }
}

data "terraform_remote_state" "edge" {
  backend = "s3"

  config = {
    bucket = "overtheuniverse-ticketservice-tfstate"
    key    = "aws/50-edge/terraform.tfstate"
    region = "ap-northeast-2"
  }
}
