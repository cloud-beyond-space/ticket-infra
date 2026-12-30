data "azurerm_kubernetes_cluster" "this" {
  name                = local.aks.name
  resource_group_name = local.aks.resource_group_name
}
