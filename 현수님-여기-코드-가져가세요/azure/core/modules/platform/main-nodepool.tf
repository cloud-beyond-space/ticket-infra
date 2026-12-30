# 앱 Pod용 노드 풀 (frontend NGINX · backend Spring Boot)
resource "azurerm_kubernetes_cluster_node_pool" "user" {
  name                  = "user"
  kubernetes_cluster_id = azurerm_kubernetes_cluster.this.id
  mode                  = "User"

  vm_size = local.aks.node_pool.user.vm_size
  zones   = local.aks.node_pool.user.zones

  vnet_subnet_id = local.aks.node_pool.user.subnet_id
  node_labels    = local.aks.node_pool.user.labels

  auto_scaling_enabled = true
  min_count            = local.aks.node_pool.user.min_count
  max_count            = local.aks.node_pool.user.max_count

  temporary_name_for_rotation = "usertmp"

  upgrade_settings {
    max_surge = local.aks.node_pool.user.max_surge
  }

  tags = local.tags

  lifecycle {
    # 노드 수는 클러스터 오토스케일러가 바꾼다
    ignore_changes = [node_count]
  }
}
