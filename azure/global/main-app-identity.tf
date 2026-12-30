# 앱 · AKS가 실행 중에 쓰는 관리 ID와 권한. 설정은 locals-app.tf
#   core · bootstrap-argocd · bootstrap-monitor-prometheus 는 여기서 만든 ID를 이름으로 찾아 쓰기만 하고 역할 할당을 만들지 않는다
#   그래서 GitHub Actions(kdt-github-action)로 core를 지웠다 다시 올려도 역할을 줄 권한이 필요 없다
#   여기는 역할을 줄 수 있는 사람 계정으로 PC에서 apply 한다

# core의 리소스 그룹. 권한의 범위라서 core를 지워도 남아야 한다(그룹이 지워지면 이 그룹에 준 권한도 없어진다)
resource "azurerm_resource_group" "core" {
  name     = local.app.resource_group_name
  location = local.app.location

  tags = local.app.tags

  lifecycle {
    prevent_destroy = true
  }
}

# ID가 바뀌면 client_id를 적어 둔 곳(ServiceAccount 등)을 모두 고쳐야 한다
resource "azurerm_user_assigned_identity" "app" {
  for_each = local.app.identities

  name                = each.value
  resource_group_name = azurerm_resource_group.github_actions.name
  location            = azurerm_resource_group.github_actions.location

  tags = local.app.tags

  lifecycle {
    prevent_destroy = true
  }
}

resource "azurerm_role_assignment" "app" {
  for_each = local.app_roles

  scope                = each.value.scope
  role_definition_name = each.value.role
  principal_id         = azurerm_user_assigned_identity.app[each.value.identity].principal_id
  principal_type       = "ServicePrincipal"
}

# AKS · core Key Vault 관리자. kdt-github-action 은 Argo CD를 설치할 때 클러스터에 접속한다
resource "azurerm_role_assignment" "admin_user" {
  for_each = {
    for pair in setproduct(var.admin_object_ids, local.app.admin_roles) : "${pair[0]}|${pair[1]}" => { object_id = pair[0], role = pair[1] }
  }

  scope                = azurerm_resource_group.core.id
  role_definition_name = each.value.role
  principal_id         = each.value.object_id
}

resource "azurerm_role_assignment" "admin_github_actions" {
  for_each = toset(local.app.admin_roles)

  scope                = azurerm_resource_group.core.id
  role_definition_name = each.value
  principal_id         = azurerm_user_assigned_identity.github_actions.principal_id
  principal_type       = "ServicePrincipal"
}

# plan이 이미 있는 리소스를 새로 고칠 때 azurerm이 부르는 조회. Reader(*/read)에 없어서 AKS 등이 생긴 뒤의 plan이 403으로 실패한다
# 쓰기 · 역할 할당 권한은 없다
resource "azurerm_role_definition" "terraform_plan" {
  name        = "${local.namespace}-terraform-plan"
  scope       = azurerm_resource_group.core.id
  description = "Read keys and connection info that terraform plan needs on the core resource group"

  permissions {
    actions = [
      "Microsoft.ContainerService/managedClusters/listClusterUserCredential/action",
      "Microsoft.Cache/redisEnterprise/databases/listKeys/action",
      "Microsoft.Communication/CommunicationServices/ListKeys/action",
      "Microsoft.Web/sites/config/list/Action",
      "Microsoft.Web/sites/publishxml/Action",
    ]
  }

  assignable_scopes = [azurerm_resource_group.core.id]
}

# core와 monitor의 plan 둘 다 AKS를 읽는다
resource "azurerm_role_assignment" "terraform_plan" {
  for_each = toset(["core-plan", "monitor-plan"])

  scope              = azurerm_resource_group.core.id
  role_definition_id = azurerm_role_definition.terraform_plan.role_definition_resource_id
  principal_id       = azurerm_user_assigned_identity.workflow[each.key].principal_id
  principal_type     = "ServicePrincipal"
}
