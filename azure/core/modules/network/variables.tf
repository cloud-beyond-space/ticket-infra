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

# Site-to-Site VPN Gateway 설정 (main-vpn.tf)
variable "vpn" {
  type = object({
    enabled    = bool
    sku        = string # VpnGw1AZ ~ VpnGw5AZ (영역 중복)
    generation = string # Generation1 · Generation2 (VpnGw1AZ는 Generation1만)
    asn        = number # Azure 쪽 BGP ASN. AWS ASN과 달라야 한다
    aws_asn    = number # AWS Virtual Private Gateway ASN (기본 64512)
  })
}

# AWS 터널 바깥 IP. 키 = 터널 이름(i0t1 · i0t2 · i1t1 · i1t2). 비어 있으면 VPN Gateway만 만든다
variable "vpn_aws_tunnel_ips" {
  type    = map(string)
  default = {}
}

# 터널별 사전 공유 키(PSK). 코드 · tfvars에 적지 않고 환경 변수(TF_VAR_infra_vpn_shared_keys)로 넘긴다
variable "vpn_shared_keys" {
  type      = map(string)
  default   = {}
  sensitive = true
}
