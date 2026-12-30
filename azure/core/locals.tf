locals {
  org         = "OverTheUniverse"
  project     = "TicketService"
  environment = var.env
  location    = "koreacentral"

  namespace = "${local.org}-${local.project}-${local.environment}"

  # 전역 고유 · 길이 제한이 있는 이름용 (Key Vault 24자, Storage 24자 소문자 · 숫자)
  # 접미사 uhyw 는 고정값이다. 앱 저장소(cloud-beyond-space/Ticket)의 k8s/overlays/aks 가 이 이름을 적어 두고 있어
  # core를 다시 만들어도 Key Vault · MySQL · Redis 이름이 같아야 한다
  short_name = "otuticket-${local.environment}-uhyw"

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

  # global/locals-app.tf 의 identities 와 이름이 같아야 한다
  identities = {
    backend             = "${local.namespace}-id-backend"
    mysql_longterm_data = "${local.namespace}-id-mysql-longterm-data"
    appgw               = "${local.namespace}-id-appgw"
    func                = "${local.namespace}-id-func"
    aks_cluster         = "${local.namespace}-id-aks-cluster"
    aks_kubelet         = "${local.namespace}-id-aks-kubelet"
    agic                = "${local.namespace}-id-agic"
  }

  infra = {
    aks = {
      version         = var.infra_aks_version
      sku_tier        = var.infra_aks_sku_tier
      node_pool       = var.infra_aks_node_pool
      monitor_metrics = { enabled = var.infra_aks_monitor_metrics_enabled }

      # Pod 대역. AKS 네트워크 설정과 노드 서브넷 NSG가 같이 쓴다. AWS VPC(10.x)와 겹치면 안 된다
      pod_cidr = "192.168.0.0/17"
    }

    appgw     = var.infra_appgw
    appgw_tls = var.infra_appgw_tls
    appgw_waf = var.infra_appgw_waf

    # 502 오류 페이지. 변수를 주지 않으면 dr-switch 의 출력값을 쓴다(PC마다 있는 tfvars에 의존하지 않게)
    appgw_error_page_url = var.dr_appgw_error_page_url != null ? var.dr_appgw_error_page_url : data.terraform_remote_state.dr_switch[0].outputs.maintenance_url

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

    mysql_longterm_data_storage_account_id = var.data_mysql_longterm_data_storage_account_id

    key_vault = {
      purge_protection_enabled = var.data_key_vault_purge_protection_enabled
    }
  }

  integration = {
    func = var.integration_func

    # 자동 장애 전환 함수
    failover = var.integration_failover
  }
}
