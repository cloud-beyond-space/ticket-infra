# 환경마다 달라지거나 다른 팀이 줘야 하는 값은 locals에 적지 않고 변수로 받는다.
# 값은 terraform.tfvars에 적는다 (저장소에 올리지 않는다. 예시는 terraform.tfvars.example)
variable "azure_vpn_gateway_ip" {
  description = "Azure VPN Gateway의 공인 IP. azure/10-network를 먼저 apply한 뒤 받는다"
  type        = string

  validation {
    condition     = can(cidrhost("${var.azure_vpn_gateway_ip}/32", 0))
    error_message = "IPv4 주소 하나를 넣는다. 예: 20.200.1.10"
  }
}
