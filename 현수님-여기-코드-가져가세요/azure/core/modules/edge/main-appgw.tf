resource "azurerm_public_ip" "appgw" {
  name                = "${local.namespace}-pip-appgw"
  resource_group_name = local.resource_group_name
  location            = local.location

  allocation_method = "Static"
  sku               = "Standard"
  zones             = local.appgw.zones

  tags = merge(local.tags, {
    Name = "${local.namespace}-pip-appgw"
  })
}

# WAF_v2일 때만 만든다. 설정은 locals.tf 의 waf 참고
# 사용자 지정 규칙(Host → 로그인 요청 수 → 전체 요청 수)을 먼저 보고, 통과한 요청을 관리 규칙(OWASP 기반)으로 검사한다
# 80 → 443 리디렉션은 사용자 지정 규칙을 거치지 않는다. 넘어간 443 요청이 검사받는다
resource "azurerm_web_application_firewall_policy" "this" {
  count = local.appgw.waf_enabled ? 1 : 0

  name                = "${local.namespace}-waf-${local.appgw.name}"
  resource_group_name = local.resource_group_name
  location            = local.location

  policy_settings {
    enabled = true
    mode    = local.waf.mode

    request_body_check = true
  }

  dynamic "custom_rules" {
    for_each = length(local.waf.allowed_hosts) > 0 ? [local.waf.allowed_hosts] : []

    content {
      name      = "BlockUnknownHost"
      priority  = 10
      rule_type = "MatchRule"
      action    = "Block"

      match_conditions {
        operator           = "Equal"
        negation_condition = true
        match_values       = custom_rules.value
        transforms         = ["Lowercase"]

        match_variables {
          variable_name = "RequestHeaders"
          selector      = "Host"
        }
      }
    }
  }

  custom_rules {
    name      = "RateLimitAuth"
    priority  = 20
    rule_type = "RateLimitRule"
    action    = "Block"

    rate_limit_duration  = "OneMin"
    rate_limit_threshold = local.waf.auth.rate_limit
    group_rate_limit_by  = "ClientAddr"

    match_conditions {
      operator     = "Contains"
      match_values = local.waf.auth.paths
      transforms   = ["Lowercase"]

      match_variables {
        variable_name = "RequestUri"
      }
    }
  }

  custom_rules {
    name      = "RateLimitPerIp"
    priority  = 30
    rule_type = "RateLimitRule"
    action    = "Block"

    rate_limit_duration  = "FiveMins"
    rate_limit_threshold = local.waf.rate_limit
    group_rate_limit_by  = "ClientAddr"

    # 조건이 꼭 있어야 한다. 쓰이지 않는 주소의 부정이라 모든 요청이 해당한다
    match_conditions {
      operator           = "IPMatch"
      negation_condition = true
      match_values       = ["255.255.255.255/32"]

      match_variables {
        variable_name = "RemoteAddr"
      }
    }
  }

  managed_rules {
    managed_rule_set {
      type    = local.waf.managed_rule_set.type
      version = local.waf.managed_rule_set.version
    }
  }

  tags = local.tags
}

# AKS의 AGIC 애드온이 이 게이트웨이를 관리한다(brownfield). AWS ALB + Load Balancer Controller에 대응한다
resource "azurerm_application_gateway" "this" {
  name                = "${local.namespace}-agw-${local.appgw.name}"
  resource_group_name = local.resource_group_name
  location            = local.location

  zones              = local.appgw.zones
  firewall_policy_id = local.appgw.waf_enabled ? azurerm_web_application_firewall_policy.this[0].id : null

  sku {
    name = local.appgw.sku
    tier = local.appgw.sku
  }

  autoscale_configuration {
    min_capacity = local.appgw.min_capacity
    max_capacity = local.appgw.max_capacity
  }

  gateway_ip_configuration {
    name      = "gateway"
    subnet_id = var.subnet_id
  }

  # 사용자 할당 ID 하나만 붙일 수 있다(시스템 할당 불가). Key Vault 인증서를 읽을 때 쓴다
  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.appgw.id]
  }

  frontend_ip_configuration {
    name                 = "public"
    public_ip_address_id = azurerm_public_ip.appgw.id
  }

  frontend_port {
    name = "http"
    port = 80
  }

  backend_address_pool {
    name = local.appgw.placeholder
  }

  backend_http_settings {
    name                  = local.appgw.placeholder
    cookie_based_affinity = "Disabled"
    port                  = 80
    protocol              = "Http"
    request_timeout       = 30
  }

  http_listener {
    name                           = local.appgw.placeholder
    frontend_ip_configuration_name = "public"
    frontend_port_name             = "http"
    protocol                       = "Http"
  }

  request_routing_rule {
    name                       = local.appgw.placeholder
    priority                   = 19500
    rule_type                  = "Basic"
    http_listener_name         = local.appgw.placeholder
    backend_address_pool_name  = local.appgw.placeholder
    backend_http_settings_name = local.appgw.placeholder
  }

  # Key Vault 인증서를 이름만 붙여 미리 올려 둔다. 443 리스너는 AGIC가 Ingress 주석을 보고 만든다
  dynamic "ssl_certificate" {
    for_each = local.tls.enabled ? [local.tls] : []

    content {
      name                = ssl_certificate.value.certificate_name
      key_vault_secret_id = ssl_certificate.value.key_vault_secret_id
    }
  }

  # DR 점검 페이지 (DR 팀 추가). 백엔드가 없을 때(평소 Azure 앱 0, 페일백 점검) 502 대신 보여 준다
  dynamic "custom_error_configuration" {
    for_each = var.custom_error_pages
    content {
      status_code           = custom_error_configuration.key
      custom_error_page_url = custom_error_configuration.value
    }
  }

  tags = merge(local.tags, {
    Name = "${local.namespace}-agw-${local.appgw.name}"
  })

  # 권한이 없으면 게이트웨이가 인증서를 못 읽어 생성 · 변경이 실패한다
  depends_on = [azurerm_role_assignment.appgw_key_vault]

  lifecycle {
    # AGIC가 바꾸는 설정은 Terraform이 되돌리지 않는다
    # ssl_certificate 는 일부러 뺐다(Terraform이 관리). 이유는 main-tls.tf 참고
    ignore_changes = [
      backend_address_pool,
      backend_http_settings,
      frontend_port,
      http_listener,
      probe,
      redirect_configuration,
      request_routing_rule,
      rewrite_rule_set,
      url_path_map,
      tags,
    ]
  }
}
