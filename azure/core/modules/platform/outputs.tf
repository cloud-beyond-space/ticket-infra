output "aks" {
  value = {
    name    = azurerm_kubernetes_cluster.this.name
    id      = azurerm_kubernetes_cluster.this.id
    version = azurerm_kubernetes_cluster.this.current_kubernetes_version
    fqdn    = azurerm_kubernetes_cluster.this.fqdn

    resource_group_name = local.resource_group_name
    node_resource_group = azurerm_kubernetes_cluster.this.node_resource_group
    oidc_issuer_url     = azurerm_kubernetes_cluster.this.oidc_issuer_url

    kubelet_identity_object_id = azurerm_user_assigned_identity.aks_kubelet.principal_id

    # Secrets Store CSI 애드온 ID. SecretProviderClass에서 워크로드 ID 대신 쓸 수 있다
    key_vault_secrets_provider_client_id = azurerm_kubernetes_cluster.this.key_vault_secrets_provider[0].secret_identity[0].client_id
  }
}

output "log_analytics_workspace_id" {
  value = azurerm_log_analytics_workspace.this.id
}
