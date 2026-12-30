locals {
  org       = "OverTheUniverse"
  project   = "TicketService"
  namespace = "${local.org}-${local.project}"
  location  = "koreacentral"

  # azurerm provider에는 default_tags가 없으므로 리소스마다 이 태그를 붙인다
  tags = {
    Organization = local.org
    Project      = local.project
    ManagedBy    = "Terraform"
  }

  resource_group = {
    name = "tfstate"
  }

  # 잠금은 Blob lease로 자동 처리된다
  storage_account = {
    name = "ticketstatestorage"

    account_tier             = "Standard"
    account_replication_type = "ZRS"
    versioning_enabled       = true

    delete_retention_days = 7
  }

  container = {
    name = "tfstate"
  }
}
