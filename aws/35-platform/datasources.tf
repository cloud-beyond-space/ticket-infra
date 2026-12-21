data "terraform_remote_state" "network" {
  backend = "s3"

  config = {
    bucket = "overtheuniverse-ticketservice-tfstate"
    key    = "aws/10-network/terraform.tfstate"
    region = "ap-northeast-2"
  }
}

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
