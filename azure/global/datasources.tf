data "azurerm_subscription" "current" {}

# terraform state 저장소 (bootstrap-state가 만든다)
data "azurerm_storage_account" "state" {
  name                = "ticketstatestorage"
  resource_group_name = "${local.namespace}-rg-tfstate"
}

# HTTPS 인증서 전용 Key Vault (cert가 만든다)
data "azurerm_key_vault" "cert" {
  name                = "kv-otu-ticket-cert"
  resource_group_name = "${local.namespace}-rg-tfstate"
}

# 앱 이미지 레지스트리 (shared가 만든다)
data "azurerm_container_registry" "shared" {
  name                = "OverTheUniverseTicketService"
  resource_group_name = "${local.namespace}-rg-shared"
}

# MySQL 장기 보관 저장소 (bootstrap-blob이 만든다)
data "azurerm_storage_account" "mysql_longterm_data" {
  name                = "stotuticketlongtermdata"
  resource_group_name = "${local.namespace}-rg-blob"
}
