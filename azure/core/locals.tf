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

  # infra-azure/shared 가 만든 레지스트리. 노드(kubelet ID)에 AcrPull 권한을 준다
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

    appgw     = var.infra_appgw
    appgw_tls = var.infra_appgw_tls

    log_analytics_retention_days = var.infra_log_analytics_retention_days

    vpn = {
      gateway     = var.infra_vpn
      tunnel_ips  = var.infra_vpn_aws_tunnel_ips
      shared_keys = var.infra_vpn_shared_keys
    }

    dns_resolver = var.infra_dns_resolver
  }

  data = {
    mysql = var.data_mysql
    redis = var.data_redis

    mysql_alert  = var.data_mysql_alert
    alert_emails = var.data_alert_emails

    # AWS Lambda → Azure(Key Vault · Blob) 쓰기용 신분
    aws_identity = var.data_aws_identity

    key_vault = {
      allowed_ips              = var.data_key_vault_allowed_ips
      purge_protection_enabled = var.data_key_vault_purge_protection_enabled
    }
  }

  integration = {
    func = var.integration_func

    # Azure → AWS 동기화(함수). 켜는 순서는 env.{env}.tfvars 참고
    event_subscription = var.integration_event_subscription
    aws_federation     = var.integration_aws_federation
    aws                = var.integration_aws
    sync               = var.integration_sync

    # 자동 장애 전환 함수
    failover = var.integration_failover
  }
}
