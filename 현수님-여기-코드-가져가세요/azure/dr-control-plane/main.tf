#
# dr-control-plane (DR 팀 추가)
#   DR 전환 · 복귀 스크립트(dr/)를 돌리는 Azure VM. 서울 리전이 죽어도 살아 있어야 해서 Azure에 둔다
#   - VMSS 로 1대를 유지한다. 같은 크기 VM 1대와 값이 같고(VMSS 추가 요금 없음), 이미지 · 설정이 코드로 고정된다
#   - 공인 IP 없음. 사람은 Bastion으로 들어가고, 나가는 길은 팀 NAT 게이트웨이(고정 IP) 하나다
#   - 스크립트 권한은 사람 계정이 아니라 이 VM의 관리 ID 에만 준다(identity_role_assignments)
#   - 도구 설치는 cloud-init(cloud-init.yaml.tftpl), 로그인 · kubeconfig · 점검은 첫 접속 뒤 dr-cp-setup.sh
#
# 팀 공유 리소스에 닿는 것: core VNet 에 서브넷 하나 추가, core NAT 게이트웨이에 그 서브넷 연결.
# core 의 VNet 은 서브넷을 따로 된 리소스로 관리해서(인라인 subnet 블록 없음) core apply 가 이 서브넷을 지우지 않는다

data "azurerm_virtual_network" "core" {
  name                = local.core.vnet_name
  resource_group_name = local.core.resource_group_name
}

data "azurerm_nat_gateway" "core" {
  name                = local.core.nat_gateway_name
  resource_group_name = local.core.resource_group_name
}

data "azurerm_public_ip" "nat" {
  name                = local.core.nat_public_ip_name
  resource_group_name = local.core.resource_group_name
}

resource "azurerm_resource_group" "this" {
  name     = "${local.namespace}-rg-dr-ops"
  location = local.location
  tags     = local.tags
}

# 서브넷은 VNet 과 같은 리소스 그룹(core)에 있어야 한다
resource "azurerm_subnet" "this" {
  name                 = "${local.namespace}-subnet-dr-ops"
  resource_group_name  = local.core.resource_group_name
  virtual_network_name = data.azurerm_virtual_network.core.name

  address_prefixes = [var.subnet_prefix]

  # 기본 아웃바운드(암시적 공용 IP)를 끄고 NAT 게이트웨이로만 나간다. Key Vault · EKS 허용 목록에 넣을 주소가 하나로 고정된다
  default_outbound_access_enabled = false
}

resource "azurerm_subnet_nat_gateway_association" "this" {
  subnet_id      = azurerm_subnet.this.id
  nat_gateway_id = data.azurerm_nat_gateway.core.id
}

# 사용자 할당 관리 ID: VMSS 인스턴스를 다시 만들어도 ID(client_id · principal_id)가 그대로라
# Azure 역할 할당과 AWS IAM 신뢰 정책을 다시 고칠 일이 없다
resource "azurerm_user_assigned_identity" "this" {
  name                = "${local.namespace}-id-dr-control-plane"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  tags                = local.tags
}

resource "azurerm_linux_virtual_machine_scale_set" "this" {
  name                = "${local.namespace}-vmss-${local.vm.name}"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location

  sku       = var.vm_size
  instances = 1

  computer_name_prefix = local.vm.name
  admin_username       = local.vm.admin_username

  disable_password_authentication = true
  admin_ssh_key {
    username   = local.vm.admin_username
    public_key = tls_private_key.ssh.public_key_openssh # 개인 키는 Key Vault 에만 (main-ssh.tf)
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "0001-com-ubuntu-server-jammy"
    sku       = "22_04-lts-gen2"
    version   = "latest"
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "Standard_LRS"
    disk_size_gb         = 30
  }

  network_interface {
    name    = "nic-${local.vm.name}"
    primary = true

    ip_configuration {
      name      = "internal"
      primary   = true
      subnet_id = azurerm_subnet.this.id
      # public_ip_address 블록 없음 = 공인 IP 없음
    }
  }

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.this.id]
  }

  # 도구 설치. 첫 부팅에 한 번 돈다(약 5분). 설치 기록: /var/log/cloud-init-output.log
  custom_data = base64encode(templatefile("${path.module}/cloud-init.yaml.tftpl", {
    admin_username   = local.vm.admin_username
    identity_client  = azurerm_user_assigned_identity.this.client_id
    setup_script_b64 = base64encode(file("${path.module}/scripts/dr-cp-setup.sh"))
    aws_cred_b64     = base64encode(file("${path.module}/scripts/aws-web-identity.sh"))
    env_example_b64  = base64encode(file("${path.module}/scripts/dr-cp.env.example"))
  }))

  # 직렬 콘솔로 부팅 문제를 볼 수 있게 한다(관리형 저장소, 따로 만들 것 없음)
  boot_diagnostics {}

  upgrade_mode  = "Manual" # 설정을 바꿔도 돌고 있는 VM을 멋대로 다시 만들지 않는다
  overprovision = false    # 1대만 띄운다(잠깐이라도 2대가 생기지 않게)

  tags = local.tags

  depends_on = [azurerm_subnet_nat_gateway_association.this] # NAT 연결 전에 부팅하면 cloud-init 다운로드가 실패한다
}

# 사람이 들어가는 길. Developer SKU 는 무료이고 전용 서브넷이 필요 없다
resource "azurerm_bastion_host" "this" {
  count = var.bastion_sku == "Developer" ? 1 : 0

  name                = "${local.namespace}-bas-dr-ops"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location

  sku                = "Developer"
  virtual_network_id = data.azurerm_virtual_network.core.id

  tags = local.tags
}

# VM 관리 ID 의 역할. Owner 권한이 있는 사람이 채워서 apply 한다(기본은 비어 있음)
resource "azurerm_role_assignment" "identity" {
  for_each = { for a in var.identity_role_assignments : "${a.role}|${a.scope}" => a }

  scope                = each.value.scope
  role_definition_name = each.value.role
  principal_id         = azurerm_user_assigned_identity.this.principal_id
  principal_type       = "ServicePrincipal"
}
