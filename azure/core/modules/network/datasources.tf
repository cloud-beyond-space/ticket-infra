# Point-to-Site VPN 의 Entra ID 로그인 주소에 테넌트 ID가 들어간다 (locals.tf 의 vpn.p2s)
data "azurerm_client_config" "current" {}
