# 앱 · AKS가 쓰는 관리 ID (global이 만들고 권한도 준다). 여기서는 붙이기만 한다
data "azurerm_user_assigned_identity" "app" {
  for_each = local.identities

  name                = each.value
  resource_group_name = "ticket-bootstrap-rg"
}

# DR 스위치 스택(azure/dr-switch)의 출력값. App Gateway 502 오류 페이지 주소를 읽는다
# state가 없으면 plan이 실패한다. 점검 페이지가 조용히 빠지는 것보다 낫다
data "terraform_remote_state" "dr_switch" {
  count = var.dr_appgw_error_page_url == null ? 1 : 0

  backend = "azurerm"
  config = {
    resource_group_name  = "OverTheUniverse-TicketService-rg-tfstate"
    storage_account_name = "ticketstatestorage"
    container_name       = "tfstate"
    key                  = "dr/switch/${var.env}/terraform.tfstate"
  }
}
