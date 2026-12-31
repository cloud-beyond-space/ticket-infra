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

data "terraform_remote_state" "vpn" {
  backend = "s3"

  config = {
    bucket = "overtheuniverse-ticketservice-tfstate"
    key    = "aws/15-vpn/terraform.tfstate"
    region = "ap-northeast-2"
  }
}

data "aws_lb_target_group" "app" {
  for_each = local.target_groups

  tags = merge(local.alb_tags, {
    "ingress.k8s.aws/resource" = each.value
  })
}