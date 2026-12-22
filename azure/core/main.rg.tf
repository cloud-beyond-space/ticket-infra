# AWS는 리전 단위로 리소스가 놓이지만 Azure는 모든 리소스가 Resource Group에 속한다. 
# 환경마다 하나 만든다
resource "azurerm_resource_group" "this" {
  name     = "${local.namespace}-rg-${local.resource_group.name}"
  location = local.location

  tags = local.tags
}
