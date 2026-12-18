output "func" {
  value = {
    name             = azurerm_function_app_flex_consumption.this.name
    default_hostname = azurerm_function_app_flex_consumption.this.default_hostname
  }
}

output "email" {
  value = {
    acs_endpoint = "https://${azurerm_communication_service.this.hostname}"
    sender       = "DoNotReply@${azurerm_email_communication_service_domain.this.mail_from_sender_domain}"
  }
}

output "eventgrid_system_topic_id" {
  value = azurerm_eventgrid_system_topic.storage.id
}
