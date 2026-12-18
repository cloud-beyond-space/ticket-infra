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

  waf = {
    mode = "Prevention"

    managed_rule_set = {
      type    = "Microsoft_DefaultRuleSet"
      version = "2.1"
    }
  }
}
