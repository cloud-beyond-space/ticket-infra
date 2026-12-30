resource "azurerm_email_communication_service" "this" {
  name                = local.email.name
  resource_group_name = local.resource_group_name
  data_location       = local.email.data_location

  tags = local.tags
}

resource "azurerm_email_communication_service_domain" "this" {
  name              = local.email.domain
  email_service_id  = azurerm_email_communication_service.this.id
  domain_management = local.email.management

  tags = local.tags
}

resource "azurerm_communication_service" "this" {
  name                = local.email.acs_name
  resource_group_name = local.resource_group_name
  data_location       = local.email.data_location

  tags = local.tags
}

resource "azurerm_communication_service_email_domain_association" "this" {
  communication_service_id = azurerm_communication_service.this.id
  email_service_domain_id  = azurerm_email_communication_service_domain.this.id
}
