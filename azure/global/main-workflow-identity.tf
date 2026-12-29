resource "azurerm_user_assigned_identity" "workflow" {
  for_each = local.workflow_identities

  name                = "${local.github_actions.identity.name}-${each.key}"
  resource_group_name = azurerm_resource_group.github_actions.name
  location            = azurerm_resource_group.github_actions.location

  tags = local.tags
}

resource "azurerm_federated_identity_credential" "workflow" {
  for_each = local.workflow_federated_credentials

  name                      = replace(each.key, "/", "-")
  user_assigned_identity_id = azurerm_user_assigned_identity.workflow[each.value.identity].id
  issuer                    = local.github_actions.issuer
  audience                  = [local.github_actions.audience]
  subject                   = each.value.subject
}

# 구독 범위 역할
resource "azurerm_role_assignment" "workflow" {
  for_each = local.workflow_roles

  scope                = data.azurerm_subscription.current.id
  role_definition_name = each.value.role
  principal_id         = azurerm_user_assigned_identity.workflow[each.value.identity].principal_id
  principal_type       = "ServicePrincipal"
}

# state 저장소를 Entra ID 인증으로 읽고 쓴다 (ARM_USE_AZUREAD). state_role 을 적은 워크플로만
resource "azurerm_role_assignment" "workflow_state" {
  for_each = { for k, w in local.workflow_identities : k => w.state_role if try(w.state_role, null) != null }

  scope                = data.azurerm_storage_account.state.id
  role_definition_name = each.value
  principal_id         = azurerm_user_assigned_identity.workflow[each.key].principal_id
  principal_type       = "ServicePrincipal"
}

# 인증서 Key Vault에 인증서를 올린다. cert_vault_role 을 적은 워크플로만
resource "azurerm_role_assignment" "workflow_cert_vault" {
  for_each = { for k, w in local.workflow_identities : k => w.cert_vault_role if try(w.cert_vault_role, null) != null }

  scope                = data.azurerm_key_vault.cert.id
  role_definition_name = each.value
  principal_id         = azurerm_user_assigned_identity.workflow[each.key].principal_id
  principal_type       = "ServicePrincipal"
}
