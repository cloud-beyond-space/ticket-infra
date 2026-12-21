resource "azurerm_private_dns_zone" "this" {
  for_each = local.private_dns_zone

  name                = each.value
  resource_group_name = local.resource_group_name

  tags = local.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "this" {
  for_each = local.private_dns_zone

  name                  = "${local.namespace}-dnslink-${each.key}"
  resource_group_name   = local.resource_group_name
  private_dns_zone_name = azurerm_private_dns_zone.this[each.key].name
  virtual_network_id    = azurerm_virtual_network.this.id

  tags = local.tags
}
