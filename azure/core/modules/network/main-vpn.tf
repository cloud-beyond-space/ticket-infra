# Site-to-Site VPN (AWS ↔ Azure). 정적 경로 · IKEv2 · 터널 2개. 구성은 locals.tf 의 vpn 참고
# 만드는 순서
#   1. 이 파일로 VPN Gateway를 만든다(30~45분). output vpn.public_ip 가 AWS Customer Gateway의 IP다
#   2. AWS에서 Customer Gateway 1개 · VPN 연결 1개(정적 경로, 터널 2개)를 만들고 정적 경로에 output vpn.azure_cidrs 를 넣는다
#   3. AWS 터널 바깥 IP 2개를 infra_vpn_aws_tunnel_ips 에, PSK 2개를 TF_VAR_infra_vpn_shared_keys 로 넣고 다시 apply한다
#
# Point-to-Site(팀원 PC → VNet)는 같은 게이트웨이의 vpn_client_configuration 블록이다(infra_vpn_p2s 로 켠다)

# 이름이 반드시 GatewaySubnet 이어야 한다. NAT 게이트웨이 · NSG를 붙이지 않는다
resource "azurerm_subnet" "gateway" {
  count = local.vpn.enabled ? 1 : 0

  name                 = "GatewaySubnet"
  resource_group_name  = local.resource_group_name
  virtual_network_name = azurerm_virtual_network.this.name

  address_prefixes = local.vpn.subnet_prefixes
}

# active-standby: 공용 IP 하나. AWS Customer Gateway 하나가 이 IP를 가리킨다
resource "azurerm_public_ip" "vpngw" {
  count = local.vpn.enabled ? 1 : 0

  name                = "${local.namespace}-pip-vpngw-main"
  resource_group_name = local.resource_group_name
  location            = local.location

  allocation_method = local.vpn.pip.allocation_method
  sku               = local.vpn.pip.sku
  zones             = local.vpn.pip.zones

  tags = merge(local.tags, {
    Name = "${local.namespace}-pip-vpngw-main"
  })
}

resource "azurerm_virtual_network_gateway" "this" {
  count = local.vpn.enabled ? 1 : 0

  name                = "${local.namespace}-vpngw-main"
  resource_group_name = local.resource_group_name
  location            = local.location

  type       = "Vpn"
  vpn_type   = "RouteBased"
  sku        = local.vpn.sku
  generation = local.vpn.generation

  # 정적 경로: BGP를 쓰지 않는다. 게이트웨이 인스턴스는 2대지만 한 대만 터널을 맺는다(장애 시 같은 공용 IP로 넘어간다)
  active_active = false
  bgp_enabled   = false

  ip_configuration {
    name                          = "vnetGatewayConfig"
    public_ip_address_id          = azurerm_public_ip.vpngw[0].id
    private_ip_address_allocation = "Dynamic"
    subnet_id                     = azurerm_subnet.gateway[0].id
  }

  # Point-to-Site. 켜면 팀원 PC가 Azure VPN 클라이언트로 붙어 VNet 사설 주소에 닿는다(설정은 locals.tf 의 vpn.p2s)
  dynamic "vpn_client_configuration" {
    for_each = local.vpn.p2s.enabled ? [local.vpn.p2s] : []

    content {
      address_space        = vpn_client_configuration.value.address_space
      vpn_client_protocols = vpn_client_configuration.value.protocols
      vpn_auth_types       = vpn_client_configuration.value.auth_types

      aad_tenant   = vpn_client_configuration.value.aad_tenant
      aad_audience = vpn_client_configuration.value.aad_audience
      aad_issuer   = vpn_client_configuration.value.aad_issuer
    }
  }

  tags = merge(local.tags, {
    Name = "${local.namespace}-vpngw-main"
  })
}

# AWS 터널 하나당 하나. 정적 경로라 AWS VPC 대역을 주소 공간으로 적는다(두 게이트웨이가 같은 대역을 가진다)
resource "azurerm_local_network_gateway" "aws" {
  for_each = local.vpn_connection

  name                = "${local.namespace}-lgw-aws-${each.key}"
  resource_group_name = local.resource_group_name
  location            = local.location

  gateway_address = each.value.outside_ip
  address_space   = local.vpn.aws_cidrs

  tags = merge(local.tags, {
    Name = "${local.namespace}-lgw-aws-${each.key}"
  })
}

resource "azurerm_virtual_network_gateway_connection" "aws" {
  for_each = local.vpn_connection

  name                = "${local.namespace}-cn-aws-${each.key}"
  resource_group_name = local.resource_group_name
  location            = local.location

  type                       = "IPsec"
  connection_protocol        = "IKEv2"
  virtual_network_gateway_id = azurerm_virtual_network_gateway.this[0].id
  local_network_gateway_id   = azurerm_local_network_gateway.aws[each.key].id

  shared_key = var.vpn_shared_keys[each.key]

  tags = merge(local.tags, {
    Name = "${local.namespace}-cn-aws-${each.key}"
  })

  lifecycle {
    precondition {
      condition     = contains(nonsensitive(keys(var.vpn_shared_keys)), each.key)
      error_message = "infra_vpn_shared_keys 에 이 터널의 PSK가 없다(TF_VAR_infra_vpn_shared_keys)."
    }
  }
}
