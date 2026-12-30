#
# VM 관리자(drops) SSH 키: 아무에게도 파일로 주지 않는다 (12-29 멘토링)
#   Terraform 이 키 쌍을 만들고 → 공개 키는 VMSS 에, 개인 키는 이 스택의 전용 Key Vault 비밀로 넣는다
#   접속: 포털 → VMSS 인스턴스 → 연결 → Bastion → 인증 "Azure Key Vault 의 SSH 개인 키" → 이 Key Vault · 비밀 선택
#   Bastion 이 접속하는 사람의 권한으로 비밀을 읽는다. 키를 내려받지 않는다
#   누가 접속할 수 있나 = ssh_key_readers 에 넣은 사람 · 그룹 (Key Vault Secrets User + Reader). 빼면 바로 못 들어간다
#
# 알아 둘 것
#   - 개인 키는 tfstate 에도 남는다(state 저장소는 Owner 급만 접근). 키를 바꾸려면 terraform apply -replace=tls_private_key.ssh
#   - core Key Vault(IP 제한)와 섞지 않으려고 전용 Key Vault 를 둔다. 네트워크는 열고 RBAC 으로만 막는다
#   - Owner 도 Key Vault 데이터(비밀) 권한은 없다. apply 하는 계정에 비밀 쓰기 역할을 주고, 반영될 때까지 기다린 뒤 쓴다

data "azurerm_client_config" "current" {}

resource "tls_private_key" "ssh" {
  algorithm = "RSA" # Bastion 의 Key Vault 개인 키 접속은 RSA(PEM) 기준으로 쓴다
  rsa_bits  = 4096
}

resource "azurerm_key_vault" "ssh" {
  # 이름은 전역에서 하나. 구독 · 환경으로 고정 접미사를 만든다 (다시 만들어도 같은 이름)
  name                = "kv-drcp-${var.env}-${substr(md5("${data.azurerm_client_config.current.subscription_id}-${local.namespace}"), 0, 6)}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tenant_id           = data.azurerm_client_config.current.tenant_id
  sku_name            = "standard"

  rbac_authorization_enabled    = true
  public_network_access_enabled = true # Bastion(포털)이 접속하는 사람 쪽에서 읽는다. RBAC 으로만 막는다
  soft_delete_retention_days    = 7
  purge_protection_enabled      = false # dev: 지웠다 다시 만들 때 같은 이름을 쓰려고 (providers.tf 의 purge_soft_delete_on_destroy)

  tags = local.tags
}

# apply 하는 계정(CI · 사람)이 비밀을 쓸 수 있게
resource "azurerm_role_assignment" "ssh_writer" {
  scope                = azurerm_key_vault.ssh.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

# 역할 할당이 Key Vault 데이터 평면에 반영되기까지 1~2분 걸린다
resource "time_sleep" "ssh_writer" {
  create_duration = "90s"
  depends_on      = [azurerm_role_assignment.ssh_writer]
}

resource "azurerm_key_vault_secret" "ssh" {
  name         = "drops-ssh-private-key"
  key_vault_id = azurerm_key_vault.ssh.id
  value        = tls_private_key.ssh.private_key_pem
  content_type = "ssh-private-key (VM ${local.vm.name}, user ${local.vm.admin_username})"

  depends_on = [time_sleep.ssh_writer]
}

# 접속할 사람 · 그룹: 비밀 읽기 + Key Vault 보기(포털에서 고르려면 필요)
resource "azurerm_role_assignment" "ssh_reader_secret" {
  for_each = toset(var.ssh_key_readers)

  scope                = azurerm_key_vault.ssh.id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = each.value
}

resource "azurerm_role_assignment" "ssh_reader_view" {
  for_each = toset(var.ssh_key_readers)

  scope                = azurerm_key_vault.ssh.id
  role_definition_name = "Reader"
  principal_id         = each.value
}
