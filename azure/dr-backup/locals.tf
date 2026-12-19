locals {
  org      = "OverTheUniverse"
  project  = "TicketService"
  location = "koreacentral"

  namespace = "${local.org}-${local.project}-${var.env}"

  tags = {
    Organization = local.org
    Project      = local.project
    Environment  = var.env
    ManagedBy    = "Terraform"
    Purpose      = "dr-backup"
  }

  container = "rds-dumps"

  # EKS 덤프 작업(CronJob)의 쿠버네티스 서비스 계정. 페더레이션 자격 증명의 subject 가 된다
  k8s = {
    namespace       = "dr-backup"
    service_account = "rds-dump"
  }
}
