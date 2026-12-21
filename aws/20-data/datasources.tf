# 10-network 계층의 결과(VPC, 서브넷)를 읽는다. 값을 손으로 옮겨 적지 않는다
data "terraform_remote_state" "network" {
  backend = "s3"

  config = {
    bucket = "overtheuniverse-ticketservice-tfstate"
    key    = "aws/10-network/terraform.tfstate"
    region = "ap-northeast-2"
  }
}
