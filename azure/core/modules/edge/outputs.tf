output "appgw" {
  value = {
    id        = azurerm_application_gateway.this.id
    name      = azurerm_application_gateway.this.name
    public_ip = azurerm_public_ip.appgw.ip_address
  }
}

# 게이트웨이 ID. AGIC 애드온 ID가 게이트웨이를 고치려면 이 ID에 Managed Identity Operator가 있어야 한다(platform 모듈이 준다)
output "appgw_identity" {
  value = {
    id           = azurerm_user_assigned_identity.appgw.id
    client_id    = azurerm_user_assigned_identity.appgw.client_id
    principal_id = azurerm_user_assigned_identity.appgw.principal_id
  }
}

# Ingress 주석 appgw.ingress.kubernetes.io/appgw-ssl-certificate 의 값. 인증서를 안 쓰면 null
output "appgw_ssl_certificate_name" {
  value = local.tls.enabled ? local.tls.certificate_name : null
}
