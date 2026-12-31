variable "env" {
  description = "환경 이름(dev · prod). 이름과 state key에 들어간다"
  type        = string
  default     = "dev"
}

variable "vm_size" {
  description = "VM 크기. 스크립트만 돌리므로 작은 등급이면 된다 (B2s_v2: 2 vCPU · 8GB). Standard_B2s 는 이 구독의 Korea Central 에서 쓸 수 없다"
  type        = string
  default     = "Standard_B2s_v2"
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

variable "dr_watch" {
  description = <<-EOT
    dr-watch 화면(dr/watch) 접속 제한. enabled = true 면 서브넷에 NSG를 붙여 source_cidrs 에서만 port 로 들어오게 한다.
    source_cidrs 는 core 의 Point-to-Site VPN 접속 대역(core: terraform output -json network 의 vpn.p2s_cidrs)을 적는다.
    port 말고 다른 포트는 건드리지 않는다(Bastion SSH 등은 그대로)
  EOT
  type = object({
    enabled      = bool
    port         = optional(number, 8787)
    source_cidrs = optional(list(string), [])
  })
  default = { enabled = false }

  validation {
    condition     = !var.dr_watch.enabled || length(var.dr_watch.source_cidrs) > 0
    error_message = "enabled = true 면 source_cidrs 에 VPN 접속 대역을 하나 이상 적는다"
  }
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
