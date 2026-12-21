data "aws_caller_identity" "current" {}

# 아래 계층의 결과를 읽는다
data "terraform_remote_state" "network" {
  backend = "s3"

  config = {
    bucket = "overtheuniverse-ticketservice-tfstate"
    key    = "aws/10-network/terraform.tfstate"
    region = "ap-northeast-2"
  }
}

data "terraform_remote_state" "data_layer" {
  backend = "s3"

  config = {
    bucket = "overtheuniverse-ticketservice-tfstate"
    key    = "aws/20-data/terraform.tfstate"
    region = "ap-northeast-2"
  }
}
