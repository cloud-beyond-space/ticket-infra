# AWS는 리전 단위로 리소스가 놓이지만 Azure는 모든 리소스가 Resource Group에 속한다.
# 그룹은 global이 만든다. 앱용 관리 ID의 권한이 이 그룹에 걸려 있어 core를 지워도 남아야 한다
data "azurerm_resource_group" "this" {
  name = "${local.namespace}-rg-${local.resource_group.name}"
}

# Key Vault · Storage · MySQL · Redis · Function 이름은 Azure 전체에서 고유해야 한다. 환경마다 4자리 접미사를 붙인다
resource "random_string" "suffix" {
  length  = 4
  upper   = false
  special = false
}
