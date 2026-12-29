resource "azurerm_role_assignment" "github_actions" {
  for_each = toset(local.github_actions.role_definition_names)

  scope                = data.azurerm_subscription.current.id
  role_definition_name = each.value
  principal_id         = azurerm_user_assigned_identity.github_actions.principal_id
  principal_type       = "ServicePrincipal"
}
