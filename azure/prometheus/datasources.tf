# core가 만든 클러스터
data "azurerm_kubernetes_cluster" "this" {
  name                = local.aks.name
  resource_group_name = local.resource_group_name
}
