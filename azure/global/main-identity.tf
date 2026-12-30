# GitHub Actions가 Azure에 로그인할 때 쓰는 관리 ID
resource "azurerm_resource_group" "github_actions" {
  name     = local.github_actions.identity.resource_group_name
  location = local.github_actions.identity.location

  tags = local.tags
}

resource "azurerm_user_assigned_identity" "github_actions" {
  name                = local.github_actions.identity.name
  resource_group_name = azurerm_resource_group.github_actions.name
  location            = azurerm_resource_group.github_actions.location

  tags = local.tags
}

# kdt-github-action 이 두 저장소의 GitHub Actions OIDC 토큰을 받게 한다
resource "azurerm_federated_identity_credential" "github_actions" {
  for_each = local.github_actions.federated_credentials

  name                      = each.key
  user_assigned_identity_id = azurerm_user_assigned_identity.github_actions.id
  issuer                    = local.github_actions.issuer
  audience                  = [local.github_actions.audience]
  subject                   = each.value
}
