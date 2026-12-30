resource "azurerm_managed_redis" "this" {
  name                = local.redis.name
  resource_group_name = local.resource_group_name
  location            = local.location

  sku_name                  = local.redis.sku_name
  high_availability_enabled = local.redis.high_availability_enabled

  # Private Endpoint로만 접근한다
  public_network_access = "Disabled"

  default_database {
    clustering_policy                  = local.redis.clustering_policy
    eviction_policy                    = local.redis.eviction_policy
    client_protocol                    = "Encrypted"
    access_keys_authentication_enabled = local.redis.access_keys_authentication_enabled
  }

  tags = merge(local.tags, {
    Name = local.redis.name
  })
}
