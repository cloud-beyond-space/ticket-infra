# 10-network 계층의 결과(VPC, 서브넷)를 읽는다. 값을 손으로 옮겨 적지 않는다
data "terraform_remote_state" "network" {
  backend = "s3"

  config = {
    bucket = "overtheuniverse-ticketservice-tfstate"
    key    = "aws/10-network/terraform.tfstate"
    region = "ap-northeast-2"
  }
}
# 00-iam 계층의 결과(AWS Backup 역할)를 읽는다
data "terraform_remote_state" "iam" {
  backend = "s3"

  config = {
    bucket = "overtheuniverse-ticketservice-tfstate"
    key    = "aws/00-iam/terraform.tfstate"
    region = "ap-northeast-2"
  }
}