resource "azuread_application" "github_actions" {
  display_name = "${local.namespace}-app-${local.github_actions.name}"
  owners       = [data.azuread_client_config.current.object_id]
}

resource "azuread_service_principal" "github_actions" {
  client_id = azuread_application.github_actions.client_id
  owners    = [data.azuread_client_config.current.object_id]
}

# GitHub Actions의 OIDC 토큰을 이 앱의 액세스 토큰으로 교환할 수 있게 한다
resource "azuread_application_federated_identity_credential" "github_actions" {
  for_each = local.github_actions.federated_credentials

  application_id = azuread_application.github_actions.id
  display_name   = each.key
  issuer         = local.github_actions.issuer
  audiences      = [local.github_actions.audience]
  subject        = each.value
}
