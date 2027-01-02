variable "namespace" {
  type = string
}

variable "tags" {
  type = map(string)
}

variable "resource_group_name" {
  type = string
}

variable "location" {
  type = string
}

# 전역 고유 이름에 쓰는 짧은 이름 (예: otuticket-dev-ab12)
variable "short_name" {
  type = string
}

# DNS Private Resolver 인바운드 엔드포인트 (main-dns-resolver.tf)
variable "dns_resolver" {
  type = object({
    enabled = bool
  })
}

# Site-to-Site VPN Gateway 설정 (main-vpn.tf)
variable "vpn" {
  type = object({
    enabled    = bool
    sku        = string       # VpnGw1AZ ~ VpnGw5AZ (영역 중복)
    generation = string       # Generation1 · Generation2 (VpnGw1AZ는 Generation1만)
    aws_cidrs  = list(string) # AWS VPC 대역. 로컬 네트워크 게이트웨이의 주소 공간(정적 경로)
  })
}

# Point-to-Site VPN (팀원 PC → VNet). VPN Gateway에 붙는 설정이라 vpn.enabled 가 true 일 때만 만들어진다
variable "vpn_p2s" {
  type = object({
    enabled       = bool
    address_space = list(string) # 접속한 PC가 받는 대역
  })
}

# AKS Pod 대역(Azure CNI Overlay). 노드 서브넷 NSG가 Pod끼리의 통신을 허용할 때 쓴다
variable "aks_pod_cidr" {
  type = string
}
