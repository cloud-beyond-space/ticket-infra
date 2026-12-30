resource "azurerm_subnet" "this" {
  for_each = local.subnet

  name                 = "${local.namespace}-subnet-${each.key}"
  resource_group_name  = local.resource_group_name
  virtual_network_name = azurerm_virtual_network.this.name

  address_prefixes = each.value.address_prefixes

  # 기본 아웃바운드(암시적 공용 IP)를 끈다. 인터넷으로 나가야 하는 서브넷은 NAT 게이트웨이를 쓴다
  default_outbound_access_enabled = each.value.private ? false : null

  # Private Endpoint에는 기본으로 NSG가 적용되지 않는다. pe 서브넷만 켠다
  private_endpoint_network_policies = each.key == "pe" ? "NetworkSecurityGroupEnabled" : null

  dynamic "delegation" {
    for_each = each.value.delegation == null ? [] : [each.value.delegation]

    content {
      name = delegation.value.name

      service_delegation {
        name    = delegation.value.service
        actions = local.join_action
      }
    }
  }
}

resource "azurerm_subnet_nat_gateway_association" "this" {
  for_each = { for k, v in local.subnet : k => v if v.nat }

  subnet_id      = azurerm_subnet.this[each.key].id
  nat_gateway_id = azurerm_nat_gateway.this.id
}
