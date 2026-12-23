resource "azurerm_role_assignment" "github_actions" {
  scope                = data.azurerm_subscription.current.id
  role_definition_name = local.github_actions.role_definition_name
  principal_id         = data.azurerm_user_assigned_identity.github_actions.principal_id
  principal_type       = "ServicePrincipal"
}
