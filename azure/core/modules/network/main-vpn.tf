# Site-to-Site VPN (AWS ↔ Azure). 구성은 locals.tf 의 vpn 참고
# 만드는 순서
#   1. 이 파일로 VPN Gateway를 만든다(30~45분). output vpn.public_ips 가 AWS Customer Gateway 2개의 IP다
#   2. AWS에서 Customer Gateway 2개(BGP ASN = output vpn.asn, 65000) · VPN 연결 2개(동적 라우팅)를 만들고,
#      터널 안쪽 대역을 output vpn.tunnels 의 inside_cidr 로 맞춘다
#   3. AWS 터널 바깥 IP 4개를 infra_vpn_aws_tunnel_ips 에, PSK 4개를 TF_VAR_infra_vpn_shared_keys 로 넣고 다시 apply한다

# 이름이 반드시 GatewaySubnet 이어야 한다. NAT 게이트웨이 · NSG를 붙이지 않는다
resource "azurerm_subnet" "gateway" {
  count = local.vpn.enabled ? 1 : 0

  name                 = "GatewaySubnet"
  resource_group_name  = local.resource_group_name
  virtual_network_name = azurerm_virtual_network.this.name

  address_prefixes = local.vpn.subnet_prefixes
}

# active-active: 게이트웨이 인스턴스마다 공용 IP 하나
resource "azurerm_public_ip" "vpngw" {
  for_each = local.vpn.enabled ? toset(["0", "1"]) : toset([])

  name                = "${local.namespace}-pip-vpngw-${each.key}"
  resource_group_name = local.resource_group_name
  location            = local.location

  allocation_method = local.vpn.pip.allocation_method
  sku               = local.vpn.pip.sku
  zones             = local.vpn.pip.zones

  tags = merge(local.tags, {
    Name = "${local.namespace}-pip-vpngw-${each.key}"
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

  active_active = true
  bgp_enabled   = true

  dynamic "ip_configuration" {
    for_each = azurerm_public_ip.vpngw

    content {
      name                          = "vnetGatewayConfig${ip_configuration.key}"
      public_ip_address_id          = ip_configuration.value.id
      private_ip_address_allocation = "Dynamic"
      subnet_id                     = azurerm_subnet.gateway[0].id
    }
  }

  bgp_settings {
    asn = local.vpn.asn

    dynamic "peering_addresses" {
      for_each = local.vpn_apipa

      content {
        ip_configuration_name = "vnetGatewayConfig${peering_addresses.key}"
        apipa_addresses       = peering_addresses.value
      }
    }
  }

  tags = merge(local.tags, {
    Name = "${local.namespace}-vpngw-main"
  })
}

# AWS 터널 하나당 하나. 주소 공간은 비우고 BGP로 경로를 받는다
resource "azurerm_local_network_gateway" "aws" {
  for_each = local.vpn_connection

  name                = "${local.namespace}-lgw-aws-${each.key}"
  resource_group_name = local.resource_group_name
  location            = local.location

  gateway_address = each.value.outside_ip

  bgp_settings {
    asn                 = local.vpn.aws_asn
    bgp_peering_address = each.value.aws_bgp_ip
  }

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
  virtual_network_gateway_id = azurerm_virtual_network_gateway.this[0].id
  local_network_gateway_id   = azurerm_local_network_gateway.aws[each.key].id

  shared_key  = var.vpn_shared_keys[each.key]
  bgp_enabled = true

  # 인스턴스 0의 터널은 primary, 인스턴스 1의 터널은 secondary 주소만 실제로 쓰인다. 나머지 칸은 상대 인스턴스의 첫 주소(기본값)
  custom_bgp_addresses {
    primary   = each.value.instance == 0 ? each.value.azure_apipa : local.vpn_apipa[0][0]
    secondary = each.value.instance == 1 ? each.value.azure_apipa : local.vpn_apipa[1][0]
  }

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
