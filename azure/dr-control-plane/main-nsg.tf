#
# dr-watch 화면 접속 제한 (팀장 추가)
#   dr-watch(dr/watch)는 이 VM에서 돌고, 전환 · 복귀 · 승인 버튼이 있다. 인터넷에는 내놓지 않고
#   core 의 Point-to-Site VPN 으로 붙은 팀원 PC에서만 연다
#   - 이 서브넷에는 NSG가 없어서 VNet 안과 VPN 너머(AWS)에서 VM의 모든 포트에 닿을 수 있었다
#   - dr-watch 포트만 다룬다: VPN 접속 대역은 허용, 그 밖은 차단. 다른 포트(Bastion SSH 등)는 기본 규칙 그대로 둔다
#   - dr_watch.enabled = false 면 아무것도 만들지 않는다
#
resource "azurerm_network_security_group" "this" {
  count = var.dr_watch.enabled ? 1 : 0

  name                = "${local.namespace}-nsg-dr-ops"
  resource_group_name = data.azurerm_resource_group.this.name
  location            = data.azurerm_resource_group.this.location

  security_rule {
    name                       = "allow-vpn-client-dr-watch"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = tostring(var.dr_watch.port)
    source_address_prefixes    = var.dr_watch.source_cidrs
    destination_address_prefix = "*"
  }

  security_rule {
    name                       = "deny-other-dr-watch"
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = tostring(var.dr_watch.port)
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }

  tags = local.tags
}

resource "azurerm_subnet_network_security_group_association" "this" {
  count = var.dr_watch.enabled ? 1 : 0

  subnet_id                 = azurerm_subnet.this.id
  network_security_group_id = azurerm_network_security_group.this[0].id
}
