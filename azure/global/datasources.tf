data "azurerm_subscription" "current" {}

data "azurerm_user_assigned_identity" "github_actions" {
  name                = local.github_actions.identity.name
  resource_group_name = local.github_actions.identity.resource_group_name
}
