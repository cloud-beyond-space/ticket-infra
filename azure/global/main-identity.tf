# kdt-github-action 이 두 저장소의 GitHub Actions OIDC 토큰을 받게 한다
resource "azurerm_federated_identity_credential" "github_actions" {
  for_each = local.github_actions.federated_credentials

  name                      = each.key
  user_assigned_identity_id = data.azurerm_user_assigned_identity.github_actions.id
  issuer                    = local.github_actions.issuer
  audience                  = [local.github_actions.audience]
  subject                   = each.value
}
