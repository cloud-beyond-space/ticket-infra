module "network" {
  source     = "./modules/network"
  namespace  = local.namespace
  short_name = local.short_name
  tags       = local.tags

  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location

  # Site-to-Site VPN (AWS ↔ Azure)
  vpn                = local.infra.vpn.gateway
  vpn_aws_tunnel_ips = local.infra.vpn.tunnel_ips
  vpn_shared_keys    = local.infra.vpn.shared_keys

  # DNS Private Resolver 인바운드 엔드포인트 (AWS → Azure 이름 풀이)
  dns_resolver = local.infra.dns_resolver
}

# 인터넷 진입점: Application Gateway (dev Standard_v2 · prod WAF_v2)
module "edge" {
  source    = "./modules/edge"
  namespace = local.namespace
  tags      = local.tags

  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location

  subnet_id = module.network.subnet["appgw"].id
  appgw     = local.infra.appgw

  # HTTPS 인증서(선택). 비어 있으면 HTTP만
  appgw_tls = local.infra.appgw_tls

  # DR 점검 페이지 (DR 팀 추가). null 이면 설정하지 않는다
  custom_error_pages = var.dr_appgw_error_page_url == null ? {} : { HttpStatus502 = var.dr_appgw_error_page_url }
}

module "platform" {
  source    = "./modules/platform"
  namespace = local.namespace
  tags      = local.tags

  resource_group_name = azurerm_resource_group.this.name
  resource_group_id   = azurerm_resource_group.this.id
  location            = azurerm_resource_group.this.location

  aks_version          = local.infra.aks.version
  aks_sku_tier         = local.infra.aks.sku_tier
  aks_node_pool        = local.infra.aks.node_pool
  aks_admin_object_ids = local.infra.aks.admin_object_ids

  aks_vnet_id = module.network.vnet.id
  aks_subnet_id = {
    system    = module.network.subnet["system"].id
    user      = module.network.subnet["user"].id
    apiserver = module.network.subnet["apiserver"].id
    appgw     = module.network.subnet["appgw"].id
  }
  aks_acr_id   = data.azurerm_container_registry.shared.id
  aks_appgw_id = module.edge.appgw.id

  # AGIC가 게이트웨이의 관리 ID를 다룰 수 있게 한다(Managed Identity Operator)
  aks_appgw_identity_id = module.edge.appgw_identity.id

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

  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location

  subnet_id = {
    mysql = module.network.subnet["mysql"].id
    pe    = module.network.subnet["pe"].id
  }
  private_dns_zone_id = module.network.private_dns_zone_id

  admin_object_ids                   = local.infra.aks.admin_object_ids
  key_vault_allowed_ips              = local.data.key_vault.allowed_ips
  key_vault_purge_protection_enabled = local.data.key_vault.purge_protection_enabled

  mysql = local.data.mysql
  redis = local.data.redis

  # MySQL 복제 경보 (복제를 걸어 둔 대기 상태에서만 켠다)
  mysql_alert  = local.data.mysql_alert
  alert_emails = local.data.alert_emails

  # AWS Lambda → Key Vault · Blob 쓰기용 관리 ID + 페더레이션 자격 증명
  aws_identity = local.data.aws_identity

  aks_oidc_issuer_url = module.platform.aks.oidc_issuer_url
}

# Functions · Event Grid · 메일 (Communication Services)
module "integration" {
  source     = "./modules/integration"
  namespace  = local.namespace
  short_name = local.short_name
  tags       = local.tags

  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location

  func_subnet_id = module.network.subnet["func"].id
  storage        = module.data.storage
  key_vault      = module.data.key_vault
  func           = local.integration.func

  # Azure → AWS 동기화: Event Grid 구독 · 함수의 AWS 인증 · AWS 대상 값
  event_subscription = local.integration.event_subscription
  aws_federation     = local.integration.aws_federation
  aws                = local.integration.aws

  # 동기화 범위(비밀 이름 접두사 · 삭제 전파)
  sync = local.integration.sync

  # 자동 장애 전환 함수: MySQL 복제 해제 → Argo CD 경로 전환
  failover = local.integration.failover
  mysql    = { host = module.data.mysql.host, admin = module.data.mysql.admin }
  aks      = { fqdn = module.platform.aks.fqdn, cluster_ca_certificate = module.platform.aks.cluster_ca_certificate }
}
