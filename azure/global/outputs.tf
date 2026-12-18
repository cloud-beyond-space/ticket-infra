# GitHub 저장소 Secrets에 등록한다
#   AZURE_CLIENT_ID       = client_id
#   AZURE_TENANT_ID       = tenant_id
#   AZURE_SUBSCRIPTION_ID = subscription_id
# object_id는 azure/core/terraform.tfvars의 infra_aks_admin_object_ids에 넣는다
output "github_actions" {
  value = {
    client_id       = azuread_application.github_actions.client_id
    tenant_id       = data.azuread_client_config.current.tenant_id
    subscription_id = data.azurerm_subscription.current.subscription_id
    object_id       = azuread_service_principal.github_actions.object_id
  }
}
