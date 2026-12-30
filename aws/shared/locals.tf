locals {
  org     = "OverTheUniverse"
  project = "TicketService"
  owner   = "HwangGyeongYoon"
  region  = "ap-northeast-2"

  namespace = lower("${local.org}-${local.project}") # overtheuniverse-ticketservice

  # 저장소 이름은 {namespace}-ecr-{name}. 앱 저장소(Ticket)의 apps.build.yml 이 같은 이름으로 push 한다
  ecr = toset(["backend", "frontend"])
}
