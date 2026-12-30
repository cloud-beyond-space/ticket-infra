output "appgw" {
  value = {
    id        = azurerm_application_gateway.this.id
    name      = azurerm_application_gateway.this.name
    public_ip = azurerm_public_ip.appgw.ip_address
  }
}

# Ingress 주석 appgw.ingress.kubernetes.io/appgw-ssl-certificate 의 값. 인증서를 안 쓰면 null
output "appgw_ssl_certificate_name" {
  value = local.tls.enabled ? local.tls.certificate_name : null
}
