output "vmss_name" {
  description = "VMSS 이름. 인스턴스 확인: az vmss list-instances -g <rg> -n <이 값> -o table"
  value       = azurerm_linux_virtual_machine_scale_set.this.name
}

output "resource_group_name" {
  value = data.azurerm_resource_group.this.name
}

output "identity" {
  description = "VM 관리 ID. client_id 는 VM 안 dr-cp.env 의 AZURE_CLIENT_ID, principal_id(object ID)는 Azure 역할 할당과 AWS IAM 신뢰 정책의 sub 에 쓴다"
  value = {
    client_id    = data.azurerm_user_assigned_identity.this.client_id
    principal_id = data.azurerm_user_assigned_identity.this.principal_id
    tenant_id    = data.azurerm_user_assigned_identity.this.tenant_id
  }
}

output "egress_ip" {
  description = "VM이 밖으로 나가는 주소(팀 NAT 게이트웨이 공인 IP). Key Vault · 백업 스토리지 등 IP 허용 목록에 넣는다"
  value       = data.azurerm_public_ip.nat.ip_address
}

output "subnet_id" {
  value = azurerm_subnet.this.id
}

output "bastion_name" {
  value = try(azurerm_bastion_host.this[0].name, null)
}

output "aks_id" {
  description = "AKS 리소스 ID. CI 가 aks-rbac.yaml 을 넣을 때 여기서 리소스 그룹과 이름을 잘라 az aks get-credentials 에 넘긴다"
  value       = "${data.azurerm_subscription.current.id}/resourceGroups/${local.core.resource_group_name}/providers/Microsoft.ContainerService/managedClusters/${local.namespace}-aks-main"
}

output "ssh_key_vault" {
  description = "Bastion 접속 때 고르는 Key Vault 와 비밀 이름 (인증: Azure Key Vault 의 SSH 개인 키, 사용자 drops)"
  value = {
    key_vault = azurerm_key_vault.ssh.name
    secret    = azurerm_key_vault_secret.ssh.name
    username  = local.vm.admin_username
  }
}

