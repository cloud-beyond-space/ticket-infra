module "network" {
  source     = "./modules/network"
  namespace  = local.namespace
  short_name = local.short_name
  tags       = local.tags

  resource_group_name = data.azurerm_resource_group.this.name
  location            = data.azurerm_resource_group.this.location

  # Site-to-Site VPN (AWS ↔ Azure)
  # 게이트웨이까지만 만든다. 연결은 사람이 직접 만든다(Terraform · 워크플로 밖)
  vpn     = local.infra.vpn.gateway
  vpn_p2s = local.infra.vpn.p2s

  # DNS Private Resolver 인바운드 엔드포인트 (AWS → Azure 이름 풀이)
  dns_resolver = local.infra.dns_resolver

  # 노드 서브넷 NSG
  aks_pod_cidr = local.infra.aks.pod_cidr
}

# 인터넷 진입점: Application Gateway (SKU는 infra_appgw.sku)
module "edge" {
  source    = "./modules/edge"
  namespace = local.namespace
  tags      = local.tags

  resource_group_name = data.azurerm_resource_group.this.name
  location            = data.azurerm_resource_group.this.location

  subnet_id = module.network.subnet["appgw"].id
  identity  = data.azurerm_user_assigned_identity.app["appgw"]
  appgw     = local.infra.appgw
  appgw_waf = local.infra.appgw_waf

  # HTTPS 인증서(선택). 비어 있으면 HTTP만
  appgw_tls = local.infra.appgw_tls

  # DR 점검 페이지 (DR 팀 추가). 비어 있으면 설정하지 않는다
  custom_error_pages = local.infra.appgw_error_page_url == "" ? {} : { HttpStatus502 = local.infra.appgw_error_page_url }
}

module "platform" {
  source    = "./modules/platform"
  namespace = local.namespace
  tags      = local.tags

  resource_group_name = data.azurerm_resource_group.this.name
  location            = data.azurerm_resource_group.this.location

  aks_version   = local.infra.aks.version
  aks_sku_tier  = local.infra.aks.sku_tier
  aks_node_pool = local.infra.aks.node_pool
  aks_pod_cidr  = local.infra.aks.pod_cidr

  aks_monitor_metrics_enabled = local.infra.aks.monitor_metrics.enabled

  aks_subnet_id = {
    system    = module.network.subnet["system"].id
    user      = module.network.subnet["user"].id
    apiserver = module.network.subnet["apiserver"].id
  }

  identity = {
    aks_cluster = data.azurerm_user_assigned_identity.app["aks_cluster"]
    aks_kubelet = data.azurerm_user_assigned_identity.app["aks_kubelet"]
    agic        = data.azurerm_user_assigned_identity.app["agic"]
  }

  # WAF 로그를 Log Analytics로 보낸다
  aks_appgw_id      = module.edge.appgw.id
  appgw_waf_enabled = local.infra.appgw.sku == "WAF_v2"

  log_analytics_retention_days = local.infra.log_analytics_retention_days

  # 노드 서브넷의 아웃바운드가 NAT 게이트웨이로 연결된 뒤에 클러스터를 만든다
  depends_on = [module.network]
}

# MySQL · Redis · Key Vault · Blob 과 Private Endpoint
module "data" {
  source     = "./modules/data"
  namespace  = local.namespace
  short_name = local.short_name
  tags       = local.tags

  resource_group_name = data.azurerm_resource_group.this.name
  location            = data.azurerm_resource_group.this.location

  subnet_id = {
    mysql = module.network.subnet["mysql"].id
    pe    = module.network.subnet["pe"].id
  }
  private_dns_zone_id = module.network.private_dns_zone_id

  # Key Vault 를 만들 때 허용 IP 목록에 넣을 주소: 이 VNet 이 밖으로 나갈 때 쓰는 NAT 게이트웨이 공인 IP
  key_vault_nat_ip = module.network.natgw.public_ip

  key_vault_purge_protection_enabled = local.data.key_vault.purge_protection_enabled

  mysql = local.data.mysql
  redis = local.data.redis

  # MySQL 복제 경보 (복제를 걸어 둔 대기 상태에서만 켠다)
  mysql_alert  = local.data.mysql_alert
  alert_emails = local.data.alert_emails

  # MySQL 장기 보관(주간 덤프)
  mysql_longterm_data_storage_account_id = local.data.mysql_longterm_data_storage_account_id

  aks_oidc_issuer_url = module.platform.aks.oidc_issuer_url

  identity = {
    backend             = data.azurerm_user_assigned_identity.app["backend"]
    mysql_longterm_data = data.azurerm_user_assigned_identity.app["mysql_longterm_data"]
  }
}

# Functions(자동 장애 전환) · 메일 (Communication Services)
module "integration" {
  source     = "./modules/integration"
  namespace  = local.namespace
  short_name = local.short_name
  tags       = local.tags

  resource_group_name = data.azurerm_resource_group.this.name
  location            = data.azurerm_resource_group.this.location

  func_subnet_id = module.network.subnet["func"].id
  storage        = module.data.storage
  key_vault      = module.data.key_vault
  func           = local.integration.func
  identity       = data.azurerm_user_assigned_identity.app["func"]

  # 자동 장애 전환 함수: MySQL 복제 해제 → Argo CD 경로 전환
  failover = local.integration.failover
  mysql    = { host = module.data.mysql.host, admin = module.data.mysql.admin }
  aks      = { fqdn = module.platform.aks.fqdn, cluster_ca_certificate = module.platform.aks.cluster_ca_certificate }
}
