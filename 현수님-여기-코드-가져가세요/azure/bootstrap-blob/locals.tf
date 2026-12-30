locals {
  org       = "OverTheUniverse"
  project   = "TicketService"
  namespace = "${local.org}-${local.project}"
  location  = "koreacentral"

  tags = {
    Organization = local.org
    Project      = local.project
    Environment  = "shared"
    ManagedBy    = "Terraform"
  }

  resource_group = {
    name = "blob"
  }

  data = {
    name      = "stotuticketlongtermdata" # 전역에서 유일, 영문 소문자 · 숫자 3~24자
    container = "mysql-longterm-data"

    account_tier             = "Standard"
    account_replication_type = "ZRS" # Archive 등급은 ZRS에서 쓸 수 없어 Cold까지만 내린다

    cold_after_days = 30
    retention_days  = 1827 # 5년(윤일 최대 2일 포함)

    delete_retention_days = 14 # 실수로 지운 파일 · 컨테이너를 되살릴 수 있는 기간
  }
}
