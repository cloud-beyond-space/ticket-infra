output "acr" {
  value = {
    id                  = azurerm_container_registry.this.id
    name                = azurerm_container_registry.this.name
    resource_group_name = azurerm_container_registry.this.resource_group_name
    login_server        = azurerm_container_registry.this.login_server

    repository_url = {
      for app in local.apps : app => "${azurerm_container_registry.this.login_server}/${app}"
    }
  }
}
