output "workspace" {
  value = {
    id             = azurerm_monitor_workspace.this.id
    query_endpoint = azurerm_monitor_workspace.this.query_endpoint # PromQL 조회 주소
  }
}

# ServiceAccount annotation azure.workload.identity/client-id 와 remote_write 설정에 넣을 값
# url · client_id · tenant_id 를 modules/monitoring/render.cjs aks 에 넘긴다
output "remote_write" {
  value = {
    url                         = local.remote_write_url
    client_id                   = data.azurerm_user_assigned_identity.remote_write.client_id
    tenant_id                   = data.azurerm_user_assigned_identity.remote_write.tenant_id
    namespace                   = local.remote_write.namespace
    service_account             = local.remote_write.service_account
    data_collection_endpoint_id = azurerm_monitor_workspace.this.default_data_collection_endpoint_id
    data_collection_rule_id     = azurerm_monitor_workspace.this.default_data_collection_rule_id
  }
}
