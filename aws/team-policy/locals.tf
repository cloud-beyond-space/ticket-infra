locals {
  org     = "OverTheUniverse"
  project = "TicketService"
  owner   = "HwangGyeongYoon"
  region  = "ap-northeast-2"

  team_policy = {
    name = "team-terraform-apply"

    # AWS에 있는 설명과 한 글자라도 다르면 정책을 지우고 다시 만들려고 한다. 바꾸지 않는다
    description = "Permissions of the terraform-apply role. Also the required permissions boundary for every role it creates."
  }
}
