# DR 실행 VM(azure/dr-control-plane)의 리소스 그룹과 권한. 관리 ID와 기본 제공 역할은 locals-app.tf 에 있다
#   VM을 만드는 kdt-github-action 은 역할을 만들 수 없어서 여기서 미리 만든다. VM을 지웠다 다시 올려도 ID와 권한은 그대로다

# 권한의 범위라서 VM을 지워도 남아야 한다
resource "azurerm_resource_group" "dr_control_plane" {
  name     = local.app.dr_resource_group_name
  location = local.app.location

  tags = merge(local.app.tags, { Purpose = "dr-control-plane" })

  lifecycle {
    prevent_destroy = true
  }
}

# 기본 제공 역할로 주면 Contributor 수준이라, DR 스크립트가 실제로 부르는 동작만 묶는다
resource "azurerm_role_definition" "dr_control_plane" {
  name        = "${local.namespace}-dev-dr-control-plane-operator"
  scope       = azurerm_resource_group.core.id
  description = "DR 실행 VM: MySQL read_only 변경, AKS 노드 풀 증설과 노드 조회, App Gateway 백엔드 상태, 사설 DNS 조회"

  permissions {
    actions = [
      "Microsoft.Resources/subscriptions/resourceGroups/read",
      # MySQL: 상태 조회, read_only 켜기 · 끄기
      "Microsoft.DBforMySQL/flexibleServers/read",
      "Microsoft.DBforMySQL/flexibleServers/configurations/read",
      "Microsoft.DBforMySQL/flexibleServers/configurations/write",
      # AKS: 접속 정보, 노드 풀 조회 · 증설
      "Microsoft.ContainerService/managedClusters/read",
      "Microsoft.ContainerService/managedClusters/listClusterUserCredential/action",
      "Microsoft.ContainerService/managedClusters/agentPools/read",
      "Microsoft.ContainerService/managedClusters/agentPools/write",
      # App Gateway: 상태 · 백엔드 상태
      "Microsoft.Network/applicationGateways/read",
      "Microsoft.Network/applicationGateways/backendhealth/action",
      "Microsoft.Network/publicIPAddresses/read",
      # 사설 DNS 영역: Azure MySQL 사설 주소 확인
      "Microsoft.Network/privateDnsZones/read",
      "Microsoft.Network/privateDnsZones/*/read",
    ]
    data_actions = [
      # kubectl get nodes
      "Microsoft.ContainerService/managedClusters/nodes/read",
    ]
  }

  assignable_scopes = [azurerm_resource_group.core.id]
}

resource "azurerm_role_assignment" "dr_control_plane_operator" {
  scope              = azurerm_resource_group.core.id
  role_definition_id = azurerm_role_definition.dr_control_plane.role_definition_resource_id
  principal_id       = azurerm_user_assigned_identity.app["dr_control_plane"].principal_id
  principal_type     = "ServicePrincipal"
}

# VM의 SSH 개인 키를 두는 Key Vault는 이 리소스 그룹에 생긴다. GitHub Actions가 키를 넣는다
resource "azurerm_role_assignment" "dr_control_plane_ssh_writer" {
  scope                = azurerm_resource_group.dr_control_plane.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = azurerm_user_assigned_identity.github_actions.principal_id
  principal_type       = "ServicePrincipal"
}

# Bastion으로 VM에 접속할 사람. Bastion이 접속하는 사람의 권한으로 SSH 키를 읽는다
resource "azurerm_role_assignment" "dr_control_plane_ssh_reader" {
  for_each = {
    for pair in setproduct(var.admin_object_ids, ["Key Vault Secrets User", "Reader"]) : "${pair[0]}|${pair[1]}" => { object_id = pair[0], role = pair[1] }
  }

  scope                = azurerm_resource_group.dr_control_plane.id
  role_definition_name = each.value.role
  principal_id         = each.value.object_id
}
