# CI 검사 시험용. 병합하지 않는다
# 보안 검사(Trivy)가 막는지 본다: HTTP 허용, TLS 1.0 허용
resource "azurerm_storage_account" "ci_gate_test" {
  name                     = "stotucigatetest"
  resource_group_name      = azurerm_resource_group.this.name
  location                 = azurerm_resource_group.this.location
  account_tier             = "Standard"
  account_replication_type = "LRS"

  https_traffic_only_enabled = false
  min_tls_version            = "TLS1_0"
}
