# aks-cluster
resource "azurerm_user_assigned_identity" "aks_cluster" {
  name                = "${local.namespace}-id-${local.identity.aks_cluster.name}"
  resource_group_name = local.resource_group_name
  location            = local.location

  tags = merge(local.tags, {
    Name = "${local.namespace}-id-${local.identity.aks_cluster.name}"
  })
}

# 노드 서브넷 연결 · NAT 게이트웨이 아웃바운드 · 내부 로드밸런서 생성에 필요하다 (AmazonEKSNetworkingPolicy · LoadBalancingPolicy)
resource "azurerm_role_assignment" "aks_cluster_network" {
  scope                = var.aks_vnet_id
  role_definition_name = local.identity.aks_cluster.role_definition_name[0]
  principal_id         = azurerm_user_assigned_identity.aks_cluster.principal_id
  principal_type       = local.identity.principal_type
}

# 클러스터 ID가 kubelet ID를 노드에 할당하려면 필요하다
resource "azurerm_role_assignment" "aks_cluster_kubelet_operator" {
  scope                = azurerm_user_assigned_identity.aks_kubelet.id
  role_definition_name = local.identity.aks_cluster.role_definition_name[1]
  principal_id         = azurerm_user_assigned_identity.aks_cluster.principal_id
  principal_type       = local.identity.principal_type
}

# kubelet identity
resource "azurerm_user_assigned_identity" "aks_kubelet" {
  name                = "${local.namespace}-id-${local.identity.aks_kubelet.name}"
  resource_group_name = local.resource_group_name
  location            = local.location

  tags = merge(local.tags, {
    Name = "${local.namespace}-id-${local.identity.aks_kubelet.name}"
  })
}

resource "azurerm_role_assignment" "aks_kubelet_acr_pull" {
  scope                = var.aks_acr_id
  role_definition_name = local.identity.aks_kubelet.role_definition_name
  principal_id         = azurerm_user_assigned_identity.aks_kubelet.principal_id
  principal_type       = local.identity.principal_type
}

#
# AGIC 애드온 ID (AKS가 만든다)
#
locals {
  agic_principal_id = azurerm_kubernetes_cluster.this.ingress_application_gateway[0].ingress_application_gateway_identity[0].object_id
}

resource "azurerm_role_assignment" "agic_appgw" {
  scope                = var.aks_appgw_id
  role_definition_name = local.identity.agic.appgw
  principal_id         = local.agic_principal_id
  principal_type       = local.identity.principal_type
}

# 게이트웨이에 사용자 할당 ID가 붙어 있으면 AGIC가 게이트웨이를 통째로 다시 쓸(PUT) 때 그 ID를 다룰 권한이 있어야 한다
# 없으면 403 LinkedAuthorizationFailed 로 Ingress가 반영되지 않는다 (AGIC 문서: appgw-ssl-certificate)
resource "azurerm_role_assignment" "agic_appgw_identity" {
  scope                = var.aks_appgw_identity_id
  role_definition_name = local.identity.agic.appgw_identity
  principal_id         = local.agic_principal_id
  principal_type       = local.identity.principal_type
}

resource "azurerm_role_assignment" "agic_rg" {
  scope                = var.resource_group_id
  role_definition_name = local.identity.agic.rg
  principal_id         = local.agic_principal_id
  principal_type       = local.identity.principal_type
}

resource "azurerm_role_assignment" "agic_subnet" {
  scope                = var.aks_subnet_id["appgw"]
  role_definition_name = local.identity.agic.subnet
  principal_id         = local.agic_principal_id
  principal_type       = local.identity.principal_type
}
