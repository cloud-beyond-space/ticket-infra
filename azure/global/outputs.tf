# GitHub 저장소(ticket-infra · Ticket) Secrets에 등록한다
#   AZURE_CLIENT_ID       = client_id
#   AZURE_TENANT_ID       = tenant_id
#   AZURE_SUBSCRIPTION_ID = subscription_id
output "github_actions" {
  value = {
    client_id       = azurerm_user_assigned_identity.github_actions.client_id
    tenant_id       = azurerm_user_assigned_identity.github_actions.tenant_id
    subscription_id = data.azurerm_subscription.current.subscription_id
    object_id       = azurerm_user_assigned_identity.github_actions.principal_id
  }
}

# 워크플로별 관리 ID의 client_id. ticket-infra Secrets에 등록한다
#   shared-plan  → AZURE_SHARED_PLAN_CLIENT_ID
#   shared-apply → AZURE_SHARED_APPLY_CLIENT_ID
#   cert-renew   → AZURE_CERT_RENEW_CLIENT_ID
#   core-plan    → AZURE_CORE_PLAN_CLIENT_ID
#   monitor-plan → AZURE_MONITOR_PLAN_CLIENT_ID
#   functions-deploy → AZURE_FUNCTIONS_DEPLOY_CLIENT_ID
output "workflow_client_ids" {
  value = { for k, v in azurerm_user_assigned_identity.workflow : k => v.client_id }
}

# 앱용 관리 ID의 client_id. ServiceAccount annotation azure.workload.identity/client-id 와 SecretProviderClass parameters.clientID 에 넣는다
output "app_client_ids" {
  value = { for k, v in azurerm_user_assigned_identity.app : k => v.client_id }
}
