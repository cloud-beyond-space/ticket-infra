# HTTPS 인증서: Let's Encrypt에서 발급받아 인증서 전용 Key Vault(main-keyvault.tf)에 올린다. 설정은 locals.tf 의 tls_cert 참고
#   ACME 계정 → 인증서 발급(Route 53 TXT로 도메인 검증) → PFX → Key Vault 인증서
#   → core의 Application Gateway가 버전 없는 비밀 ID로 읽는다(새 버전이 올라오면 4시간 안에 스스로 바꾼다)
# 계정 키 · 인증서 개인 키가 이 스택의 state에 들어간다. state는 state 저장소(ticketstatestorage)에 있다

resource "tls_private_key" "acme_account" {
  algorithm   = "ECDSA"
  ecdsa_curve = "P256"
}

# 연락처(이메일)는 등록하지 않는다. 만료 감시는 Key Vault 쪽에서 한다
resource "acme_registration" "this" {
  account_key_pem = tls_private_key.acme_account.private_key_pem
}

resource "acme_certificate" "this" {
  account_key_pem = acme_registration.this.account_key_pem
  common_name     = local.tls_cert.common_name
  key_type        = local.tls_cert.key_type

  min_days_remaining = local.tls_cert.min_days_remaining

  # Key Vault로 PFX를 가져올 때 암호 없이 넣는다
  certificate_p12_password = ""

  dns_challenge {
    provider = local.tls_cert.dns_provider

    config = local.tls_cert.dns_provider == "exec" ? {
      EXEC_PATH                = abspath("${path.module}/scripts/acme-dns-manual.sh")
      EXEC_PROPAGATION_TIMEOUT = tostring(local.tls_cert.dns_wait_seconds)
      EXEC_POLLING_INTERVAL    = "30"
    } : {}
  }
}

resource "azurerm_key_vault_certificate" "tls" {
  name         = local.tls_cert.key_vault_certificate_name
  key_vault_id = azurerm_key_vault.cert.id

  certificate {
    contents = acme_certificate.this.certificate_p12
    password = ""
  }

  tags = merge(local.tags, {
    Name = local.tls_cert.key_vault_certificate_name
  })

  # 볼트 데이터 권한(Key Vault Administrator)이 먼저 있어야 한다
  depends_on = [azurerm_role_assignment.key_vault_cert_admin]
}
