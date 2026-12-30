locals {
  private_endpoint_target = {
    key_vault = azurerm_key_vault.this.id
    redis     = azurerm_managed_redis.this.id
    blob      = azurerm_storage_account.this.id
  }
}

resource "azurerm_private_endpoint" "this" {
  for_each = local.private_endpoint

  name                = "${local.namespace}-pe-${each.key}"
  resource_group_name = local.resource_group_name
  location            = local.location
  subnet_id           = var.subnet_id["pe"]

  private_service_connection {
    name                           = "${local.namespace}-psc-${each.key}"
    private_connection_resource_id = local.private_endpoint_target[each.key]
    subresource_names              = [each.value.subresource]
    is_manual_connection           = false
  }

  # 사설 IP를 사설 DNS 영역에 자동 등록한다
  private_dns_zone_group {
    name                 = each.key
    private_dns_zone_ids = [var.private_dns_zone_id[each.key]]
  }

  tags = local.tags
}
