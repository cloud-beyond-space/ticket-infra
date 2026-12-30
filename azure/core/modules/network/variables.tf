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

# AWS 터널 바깥 IP. 키 = 터널 이름(t1 · t2). 비어 있으면 VPN Gateway만 만든다
variable "vpn_aws_tunnel_ips" {
  type    = map(string)
  default = {}
}

# Point-to-Site VPN (팀원 PC → VNet). VPN Gateway에 붙는 설정이라 vpn.enabled 가 true 일 때만 만들어진다
variable "vpn_p2s" {
  type = object({
    enabled       = bool
    address_space = list(string) # 접속한 PC가 받는 대역
  })
}

# 터널별 사전 공유 키(PSK). 코드 · tfvars에 적지 않고 환경 변수(TF_VAR_infra_vpn_shared_keys)로 넘긴다
variable "vpn_shared_keys" {
  type      = map(string)
  default   = {}
  sensitive = true
}

# AKS Pod 대역(Azure CNI Overlay). 노드 서브넷 NSG가 Pod끼리의 통신을 허용할 때 쓴다
variable "aks_pod_cidr" {
  type = string
}
