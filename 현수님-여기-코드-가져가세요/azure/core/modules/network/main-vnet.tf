resource "azurerm_virtual_network" "this" {
  name                = "${local.namespace}-vnet-${local.vnet.name}"
  resource_group_name = local.resource_group_name
  location            = local.location

  address_space = local.vnet.address_space

  tags = merge(local.tags, {
    Name = "${local.namespace}-vnet-${local.vnet.name}"
  })
}
