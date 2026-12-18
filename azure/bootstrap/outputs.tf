output "backend" {
  value = {
    resource_group_name  = azurerm_resource_group.this.name
    storage_account_name = azurerm_storage_account.this.name
    container_name       = azurerm_storage_container.this.name
  }
}

# core의 App Gateway가 인증서를 읽을 Key Vault (infra_appgw 인증서 설정에 넣는다)
output "key_vault_cert" {
  value = {
    id        = azurerm_key_vault.cert.id
    name      = azurerm_key_vault.cert.name
    vault_uri = azurerm_key_vault.cert.vault_uri
  }
}

# core/env.{env}.tfvars 의 infra_appgw_tls 에 그대로 넣는 값
output "appgw_tls" {
  value = {
    key_vault_id        = azurerm_key_vault.cert.id
    key_vault_secret_id = azurerm_key_vault_certificate.tls.versionless_secret_id
  }
}

output "tls_cert" {
  value = {
    common_name = acme_certificate.this.common_name
    not_after   = acme_certificate.this.certificate_not_after
  }
}
