locals {
  org         = "OverTheUniverse"
  project     = "TicketService"
  environment = var.env
  location    = "koreacentral"

  namespace = "${local.org}-${local.project}-${local.environment}"

  # 전역 고유 · 길이 제한이 있는 이름용 (Key Vault 24자, Storage 24자 소문자 · 숫자)
  short_name = "otuticket-${local.environment}-${random_string.suffix.result}"

  # azurerm provider에는 default_tags가 없으므로 모듈에 넘겨 리소스마다 붙임;
  tags = {
    Organization = local.org
    Project      = local.project
    Environment  = local.environment
    ManagedBy    = "Terraform"
  }

  resource_group = {
    name = "core"
  }

  # azure/shared 가 만든 레지스트리. 노드(kubelet ID)에 AcrPull 권한을 준다
  shared = {
    acr = {
      name                = "OverTheUniverseTicketService"
      resource_group_name = "OverTheUniverse-TicketService-rg-shared"
    }
  }

  infra = {
    aks = {
      version          = var.infra_aks_version
      sku_tier         = var.infra_aks_sku_tier
      node_pool        = var.infra_aks_node_pool
      admin_object_ids = var.infra_aks_admin_object_ids
    }

    appgw = var.infra_appgw

    log_analytics_retention_days = var.infra_log_analytics_retention_days

    vpn = {
      gateway     = var.infra_vpn
      tunnel_ips  = var.infra_vpn_aws_tunnel_ips
      shared_keys = var.infra_vpn_shared_keys
    }
  }

  data = {
    mysql = var.data_mysql
    redis = var.data_redis

    key_vault = {
      allowed_ips              = var.data_key_vault_allowed_ips
      purge_protection_enabled = var.data_key_vault_purge_protection_enabled
    }
  }

  integration = {
    func = var.integration_func
  }
}
