locals {
  org      = "OverTheUniverse"
  project  = "TicketService"
  location = "koreacentral"

  namespace = "${local.org}-${local.project}-${var.env}"

  tags = {
    Organization = local.org
    Project      = local.project
    Environment  = var.env
    ManagedBy    = "Terraform"
    Purpose      = "dr-control-plane"
  }

  # 팀 core 스택이 만든 것. 이름 규칙이 같아 이름으로 찾는다(바꿨으면 변수로 넘긴다)
  core = {
    resource_group_name = coalesce(var.core.resource_group_name, "${local.namespace}-rg-core")
    vnet_name           = coalesce(var.core.vnet_name, "${local.namespace}-vnet-main")
    nat_gateway_name    = coalesce(var.core.nat_gateway_name, "${local.namespace}-natgw-main")
    nat_public_ip_name  = coalesce(var.core.nat_public_ip_name, "${local.namespace}-pip-natgw")
  }

  vm = {
    name           = "dr-control-plane"
    admin_username = "drops"
  }
}
