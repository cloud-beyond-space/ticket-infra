variable "env" {
  description = "환경 이름(dev · prod). 이름과 state key에 들어간다"
  type        = string
  default     = "dev"
}

variable "admin_ssh_public_key" {
  description = "VM 관리자(drops) SSH 공개 키. Bastion으로 들어갈 때 이 키의 개인 키를 쓴다. 개인 키는 각자 PC에만 둔다 (ssh-keygen -t ed25519 -f ~/.ssh/dr-cp)"
  type        = string

  validation {
    condition     = can(regex("^ssh-(ed25519|rsa) ", var.admin_ssh_public_key))
    error_message = "ssh-ed25519 또는 ssh-rsa 로 시작하는 공개 키 한 줄"
  }
}

variable "vm_size" {
  description = "VM 크기. 스크립트만 돌리므로 작은 등급이면 된다 (B2s: 2 vCPU · 4GB, 월 약 38달러)"
  type        = string
  default     = "Standard_B2s"
}

variable "subnet_prefix" {
  description = "dr-control-plane 전용 서브넷. 팀 VNet(172.16.0.0/16)에서 core 가 쓰지 않는 대역 (core: 0/27 · 1 · 2 · 3/28 · 10 · 11 · 20/28 · 30 · 40)"
  type        = string
  default     = "172.16.50.0/28"
}

variable "bastion_sku" {
  description = "접속용 Bastion. Developer(무료, 개발 · 테스트용, 지원 지역 한정) 또는 None(만들지 않음). Basic 이상은 AzureBastionSubnet(/26)과 월 약 140달러가 필요해 여기서는 만들지 않는다"
  type        = string
  default     = "Developer"

  validation {
    condition     = contains(["Developer", "None"], var.bastion_sku)
    error_message = "Developer 또는 None"
  }
}

variable "assign_roles" {
  description = "VM 관리 ID 에 웜 실행 권한(main-roles.tf)을 만든다. 역할 할당은 Owner(또는 User Access Administrator)만 만들 수 있어 기본은 false. 권한 있는 사람이 -var assign_roles=true 로 apply 한다"
  type        = bool
  default     = false
}

variable "allow_agic_restart" {
  description = "AKS kube-system 네임스페이스 쓰기 권한(AKS RBAC Writer). failover 7단계가 AGIC 403 때 AGIC 를 다시 띄울 때만 쓴다. 범위가 넓어 기본은 false (없으면 다시 띄우기만 실패하고 전환은 계속된다)"
  type        = bool
  default     = false
}

variable "identity_role_assignments" {
  description = <<-EOT
    assign_roles 밖에 더 줄 역할(예: 파일럿 · 백업 전략용 core Contributor). 보통 비워 둔다.
    역할 할당은 Owner(또는 User Access Administrator)만 만들 수 있다
      예) [{ scope = "<AKS 리소스 ID>", role = "Azure Kubernetes Service Cluster User Role" }]
  EOT
  type = list(object({
    scope = string
    role  = string
  }))
  default = []
}

variable "core" {
  description = "팀 core 스택 리소스 이름. 비우면 이름 규칙으로 찾는다"
  type = object({
    resource_group_name = optional(string)
    vnet_name           = optional(string)
    nat_gateway_name    = optional(string)
    nat_public_ip_name  = optional(string)
  })
  default = {}
}
