locals {
  namespace = var.namespace
  tags      = var.tags

  resource_group_name = var.resource_group_name
  location            = var.location

  appgw = {
    name = "main"

    sku          = var.appgw.sku
    min_capacity = var.appgw.min_capacity
    max_capacity = var.appgw.max_capacity
    zones        = var.appgw.zones

    waf_enabled = var.appgw.sku == "WAF_v2"

    # AGIC가 Ingress를 보고 리스너 · 백엔드 · 규칙을 채운다. 아래는 생성에 필요한 자리표시 설정이다
    placeholder = "agic-placeholder"
  }

  # HTTPS용 인증서. Key Vault ID와 비밀 ID를 둘 다 줘야 켜진다
  tls = {
    enabled = var.appgw_tls.key_vault_id != null && var.appgw_tls.key_vault_secret_id != null

    # Ingress 주석 appgw.ingress.kubernetes.io/appgw-ssl-certificate 에 쓰는 이름. 바꾸면 Ingress도 같이 바꾼다
    certificate_name = "appgw-tls"

    key_vault_id        = var.appgw_tls.key_vault_id
    key_vault_secret_id = var.appgw_tls.key_vault_secret_id

    # 게이트웨이 ID가 인증서(비밀)를 읽는 권한
    role = "Key Vault Secrets User"
  }

  waf = {
    mode = "Prevention"

    managed_rule_set = {
      type    = "Microsoft_DefaultRuleSet"
      version = "2.1"
    }
  }
}
