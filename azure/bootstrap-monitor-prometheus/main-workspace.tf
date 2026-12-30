# Prometheus 지표를 저장하고 PromQL로 조회하는 곳. 클러스터를 지워도 지표가 남는다
resource "azurerm_monitor_workspace" "this" {
  name                = local.workspace.name
  resource_group_name = local.resource_group_name
  location            = local.location

  tags = local.workspace.tags

  lifecycle {
    prevent_destroy = true
  }
}
