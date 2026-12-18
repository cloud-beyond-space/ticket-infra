output "appgw" {
  value = {
    id        = azurerm_application_gateway.this.id
    name      = azurerm_application_gateway.this.name
    public_ip = azurerm_public_ip.appgw.ip_address
  }
}
