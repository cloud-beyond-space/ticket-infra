data "azurerm_container_registry" "shared" {
  name                = local.shared.acr.name
  resource_group_name = local.shared.acr.resource_group_name
}