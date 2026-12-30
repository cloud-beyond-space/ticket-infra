resource "azurerm_role_assignment" "github_actions" {
  for_each = toset(local.github_actions.role_definition_names)

  scope                = data.azurerm_subscription.current.id
  role_definition_name = each.value
  principal_id         = azurerm_user_assigned_identity.github_actions.principal_id
  principal_type       = "ServicePrincipal"
}

# core apply 가 state 저장소를 Entra ID 인증으로 읽고 쓴다 (ARM_USE_AZUREAD). 구독 Contributor 에는 blob 읽기 · 쓰기가 없다
resource "azurerm_role_assignment" "github_actions_state" {
  scope                = data.azurerm_storage_account.state.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azurerm_user_assigned_identity.github_actions.principal_id
  principal_type       = "ServicePrincipal"
}
