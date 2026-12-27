data "aws_caller_identity" "current" {}

data "aws_lb" "ingress" {
  tags = local.alb_tags
}

data "terraform_remote_state" "edge" {
  backend = "s3"

  config = {
    bucket = "overtheuniverse-ticketservice-tfstate"
    key    = "aws/50-edge/terraform.tfstate"
    region = "ap-northeast-2"
  }
}
