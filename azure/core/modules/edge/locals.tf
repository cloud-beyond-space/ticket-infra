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

  # 전환 뒤 사용자와 공인 IP로 직접 오는 요청은 CloudFront WAF를 거치지 않는다. 그래서 게이트웨이에서 같은 수준으로 검사한다
  waf = {
    # Detection: 기록만 한다(사용자 지정 규칙도 차단하지 않는다). Prevention: 차단한다
    mode = var.appgw_waf.mode

    managed_rule_set = {
      type    = "Microsoft_DefaultRuleSet"
      version = "2.2"
    }

    # 받아 줄 Host. 공인 IP로 접속하면 Host가 IP라서 걸린다. 비우면 규칙을 만들지 않는다
    # 도메인을 알고 Host를 맞춘 직접 접속은 정상 사용자와 구분할 수 없다. 그 요청은 관리 규칙과 요청 수 제한이 본다
    allowed_hosts = flatten([for h in var.appgw_waf.allowed_hosts : [lower(h), "${lower(h)}:80", "${lower(h)}:443"]])

    # 같은 IP에서 5분 동안 허용하는 요청 수
    rate_limit = var.appgw_waf.rate_limit

    # 로그인 · 가입은 따로 더 낮게 건다(비밀번호 대입 · 대량 가입). 같은 IP에서 1분 동안
    auth = {
      paths      = ["/api/auth/login", "/api/auth/signup"]
      rate_limit = var.appgw_waf.auth_rate_limit
    }
  }
}
