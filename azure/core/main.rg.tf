# AWS는 리전 단위로 리소스가 놓이지만 Azure는 모든 리소스가 Resource Group에 속한다.
# 그룹은 global이 만든다. 앱용 관리 ID의 권한이 이 그룹에 걸려 있어 core를 지워도 남아야 한다
data "azurerm_resource_group" "this" {
  name = "${local.namespace}-rg-${local.resource_group.name}"
}
