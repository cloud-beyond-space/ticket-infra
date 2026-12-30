resource "azurerm_public_ip" "natgw" {
  name                = "${local.namespace}-pip-${local.pip.name}"
  resource_group_name = local.resource_group_name
  location            = local.location

  allocation_method = local.pip.allocation_method
  sku               = local.pip.sku
  zones             = local.pip.zones

  tags = merge(local.tags, {
    Name = "${local.namespace}-pip-${local.pip.name}"
  })
}

resource "azurerm_nat_gateway" "this" {
  name                = "${local.namespace}-natgw-${local.natgw.name}"
  resource_group_name = local.resource_group_name
  location            = local.location

  sku_name                = local.natgw.sku
  idle_timeout_in_minutes = local.natgw.idle_timeout_in_minutes

  tags = merge(local.tags, {
    Name = "${local.namespace}-natgw-${local.natgw.name}"
  })
}

resource "azurerm_nat_gateway_public_ip_association" "this" {
  nat_gateway_id       = azurerm_nat_gateway.this.id
  public_ip_address_id = azurerm_public_ip.natgw.id
}
