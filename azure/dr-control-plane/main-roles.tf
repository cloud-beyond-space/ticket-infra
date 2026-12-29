#
# VM 관리 ID 권한 (Azure). 근거: 노션 "dr-control-plane 실행 권한 (AWS · Azure)" 4장, 기준 전략 웜
#   역할 할당은 Owner(또는 User Access Administrator)만 만들 수 있다. 그래서 assign_roles = false 가 기본이고,
#   권한 있는 사람이 terraform apply -var assign_roles=true 로 만든다
#   대상 리소스 ID는 팀 core · dr-switch state 에서 읽는다(같은 state 저장소, Storage Blob Data Reader 필요)
#
# | 범위                    | 역할                                         | 쓰는 곳 |
# | core 리소스 그룹         | 사용자 지정 dr-control-plane-operator         | MySQL read_only, 노드 풀 증설, AKS 자격 증명 · 노드 조회, App Gateway 백엔드 상태, 사설 DNS 조회 |
# | core 리소스 그룹         | Monitoring Reader                            | 지표 · 활동 로그 · Log Analytics 조회 (판단, 1차 점검 C11) |
# | AKS ticketing 네임스페이스 | Azure Kubernetes Service RBAC Writer         | backend 증설, rollout, mysql-toolbox exec(복제 중지 · 시작) |
# | AKS kube-system (선택)   | Azure Kubernetes Service RBAC Writer         | failover 7단계 AGIC 403 때 다시 띄우기 (allow_agic_restart) |
# | core Key Vault          | Key Vault Secrets Officer                    | MySQL 관리자 비밀번호 읽기, 복귀용 복제 계정 비밀번호 만들기 · 지우기 |
# | 스위치 스토리지 $web     | Storage Blob Data Contributor                | switch.sh ALLOW / DENY |

data "azurerm_subscription" "current" {}

data "terraform_remote_state" "core" {
  count   = var.assign_roles ? 1 : 0
  backend = "azurerm"

  config = {
    resource_group_name  = "OverTheUniverse-TicketService-rg-tfstate"
    storage_account_name = "ticketstatestorage"
    container_name       = "tfstate"
    key                  = "aks/core/${var.env}/terraform.tfstate"
    use_azuread_auth     = true
  }
}

data "terraform_remote_state" "switch" {
  count   = var.assign_roles ? 1 : 0
  backend = "azurerm"

  config = {
    resource_group_name  = "OverTheUniverse-TicketService-rg-tfstate"
    storage_account_name = "ticketstatestorage"
    container_name       = "tfstate"
    key                  = "dr/switch/${var.env}/terraform.tfstate"
    use_azuread_auth     = true
  }
}

locals {
  core_rg_id = "${data.azurerm_subscription.current.id}/resourceGroups/${local.core.resource_group_name}"

  # assign_roles = false 이면 state 를 읽지 않으므로 빈 값으로 둔다
  roles = {
    aks_id        = try(data.terraform_remote_state.core[0].outputs.platform_aks.id, "")
    key_vault_id  = try(data.terraform_remote_state.core[0].outputs.data.key_vault.id, "")
    switch_web_id = try("${data.azurerm_subscription.current.id}/resourceGroups/${data.terraform_remote_state.switch[0].outputs.resource_group_name}/providers/Microsoft.Storage/storageAccounts/${data.terraform_remote_state.switch[0].outputs.account_name}/blobServices/default/containers/$web", "")
  }
}

# 기본 제공 역할로 주면 Contributor 수준이라, 스크립트가 실제로 부르는 동작만 묶는다
resource "azurerm_role_definition" "operator" {
  count = var.assign_roles ? 1 : 0

  name        = "${local.namespace}-dr-control-plane-operator"
  scope       = local.core_rg_id
  description = "DR 실행 VM(dr-control-plane): MySQL read_only 변경, AKS 노드 풀 증설 · 노드 조회, App Gateway 백엔드 상태, 사설 DNS 조회"

  permissions {
    actions = [
      "Microsoft.Resources/subscriptions/resourceGroups/read",
      # Azure MySQL: 상태 조회, read_only OFF/ON (failover 6단계, failback 2단계)
      "Microsoft.DBforMySQL/flexibleServers/read",
      "Microsoft.DBforMySQL/flexibleServers/configurations/read",
      "Microsoft.DBforMySQL/flexibleServers/configurations/write",
      # AKS: 자격 증명(az aks get-credentials), 노드 풀 조회 · 증설(failover 4단계 AZ_USER_NODES)
      "Microsoft.ContainerService/managedClusters/read",
      "Microsoft.ContainerService/managedClusters/listClusterUserCredential/action",
      "Microsoft.ContainerService/managedClusters/agentPools/read",
      "Microsoft.ContainerService/managedClusters/agentPools/write",
      # App Gateway: 상태 · 백엔드 상태(1차 점검 C2)
      "Microsoft.Network/applicationGateways/read",
      "Microsoft.Network/applicationGateways/backendhealth/action",
      "Microsoft.Network/publicIPAddresses/read",
      # 사설 DNS 영역: Azure MySQL 사설 주소 확인
      "Microsoft.Network/privateDnsZones/read",
      "Microsoft.Network/privateDnsZones/*/read",
    ]
    data_actions = [
      # kubectl get nodes (판단 5번, failover 4단계). 네임스페이스 밖 리소스라 RBAC Writer(네임스페이스)로는 안 된다
      "Microsoft.ContainerService/managedClusters/nodes/read",
    ]
  }

  assignable_scopes = [local.core_rg_id]
}

resource "azurerm_role_assignment" "operator" {
  count = var.assign_roles ? 1 : 0

  scope              = local.core_rg_id
  role_definition_id = azurerm_role_definition.operator[0].role_definition_resource_id
  principal_id       = azurerm_user_assigned_identity.this.principal_id
  principal_type     = "ServicePrincipal"
}

resource "azurerm_role_assignment" "builtin" {
  for_each = var.assign_roles ? merge(
    {
      monitoring = { scope = local.core_rg_id, role = "Monitoring Reader" }
      aks_app    = { scope = "${local.roles.aks_id}/namespaces/ticketing", role = "Azure Kubernetes Service RBAC Writer" }
      key_vault  = { scope = local.roles.key_vault_id, role = "Key Vault Secrets Officer" }
      switch     = { scope = local.roles.switch_web_id, role = "Storage Blob Data Contributor" }
    },
    var.allow_agic_restart ? {
      aks_agic = { scope = "${local.roles.aks_id}/namespaces/kube-system", role = "Azure Kubernetes Service RBAC Writer" }
    } : {}
  ) : {}

  scope                = each.value.scope
  role_definition_name = each.value.role
  principal_id         = azurerm_user_assigned_identity.this.principal_id
  principal_type       = "ServicePrincipal"
}
