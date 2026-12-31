#
# VM 관리자(drops) SSH 키: 아무에게도 파일로 주지 않는다 (12-29 멘토링)
#   Terraform 이 키 쌍을 만들고 → 공개 키는 VMSS 에, 개인 키는 이 스택의 전용 Key Vault 비밀로 넣는다
#   접속: 포털 → VMSS 인스턴스 → 연결 → Bastion → 인증 "Azure Key Vault 의 SSH 개인 키" → 이 Key Vault · 비밀 선택
#   Bastion 이 접속하는 사람의 권한으로 비밀을 읽는다. 키를 내려받지 않는다
#   누가 접속할 수 있나 = azure/global 의 admin_object_ids 에 적은 사람 (Key Vault Secrets User + Reader)
#
# 알아 둘 것
#   - 개인 키는 tfstate 에도 남는다(state 저장소는 Owner 급만 접근). 키를 바꾸려면 terraform apply -replace=tls_private_key.ssh
#   - core Key Vault(IP 제한)와 섞지 않으려고 전용 Key Vault 를 둔다. 네트워크는 열고 RBAC 으로만 막는다
#   - Owner 도 Key Vault 데이터(비밀) 권한은 없다. 비밀 쓰기 역할은 azure/global 이 kdt-github-action 에만 준다. 그래서 apply 는 GitHub Actions 로 한다

data "azurerm_client_config" "current" {}

resource "tls_private_key" "ssh" {
  algorithm = "RSA" # Bastion 의 Key Vault 개인 키 접속은 RSA(PEM) 기준으로 쓴다
  rsa_bits  = 4096
}

# 네트워크를 열어 두는 이유: Bastion(포털)이 접속하는 사람의 브라우저에서 이 Key Vault 를 읽는다. RBAC 으로만 막는다
#trivy:ignore:AZU-0013
resource "azurerm_key_vault" "ssh" {
  # 이름은 전역에서 하나. 구독 · 환경으로 고정 접미사를 만든다 (다시 만들어도 같은 이름)
  name                = "kv-drcp-${var.env}-${substr(md5("${data.azurerm_client_config.current.subscription_id}-${local.namespace}"), 0, 6)}"
  location            = data.azurerm_resource_group.this.location
  resource_group_name = data.azurerm_resource_group.this.name
  tenant_id           = data.azurerm_client_config.current.tenant_id
  sku_name            = "standard"

  rbac_authorization_enabled    = true
  public_network_access_enabled = true # Bastion(포털)이 접속하는 사람 쪽에서 읽는다. RBAC 으로만 막는다
  soft_delete_retention_days    = 7
  purge_protection_enabled      = false # dev: 지웠다 다시 만들 때 같은 이름을 쓰려고 (providers.tf 의 purge_soft_delete_on_destroy)

  tags = local.tags
}

resource "azurerm_key_vault_secret" "ssh" {
  name         = "drops-ssh-private-key"
  key_vault_id = azurerm_key_vault.ssh.id
  value        = tls_private_key.ssh.private_key_pem
  content_type = "ssh-private-key (VM ${local.vm.name}, user ${local.vm.admin_username})"
}
