resource "azurerm_eventgrid_system_topic" "storage" {
  name                = "${local.namespace}-egst-${local.eventgrid.name}"
  resource_group_name = local.resource_group_name
  location            = local.location

  source_resource_id = var.storage.id
  topic_type         = local.eventgrid.topic_type

  tags = local.tags
}
