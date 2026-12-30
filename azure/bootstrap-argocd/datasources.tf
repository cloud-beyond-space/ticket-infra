data "azurerm_kubernetes_cluster" "this" {
  name                = local.aks.name
  resource_group_name = local.aks.resource_group_name
}

data "azurerm_subscription" "current" {}

data "azurerm_user_assigned_identity" "agic" {
  name                = local.agic.identity_name
  resource_group_name = "ticket-bootstrap-rg"
}
