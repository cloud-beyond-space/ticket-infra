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
  func           = local.integration.func
}
