# GitHub 저장소(ticket-infra · Ticket) Secrets에 등록한다
#   AZURE_CLIENT_ID       = client_id
#   AZURE_TENANT_ID       = tenant_id
#   AZURE_SUBSCRIPTION_ID = subscription_id
# object_id는 core/terraform.tfvars의 infra_aks_admin_object_ids에 넣는다(CI가 kubectl · Argo CD 설치를 할 때)
output "github_actions" {
  value = {
    client_id       = data.azurerm_user_assigned_identity.github_actions.client_id
    tenant_id       = data.azurerm_user_assigned_identity.github_actions.tenant_id
    subscription_id = data.azurerm_subscription.current.subscription_id
    object_id       = data.azurerm_user_assigned_identity.github_actions.principal_id
  }
}
