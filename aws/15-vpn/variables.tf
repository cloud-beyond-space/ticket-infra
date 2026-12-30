# 환경마다 달라지거나 다른 팀이 줘야 하는 값은 locals에 적지 않고 변수로 받는다.
# 값은 terraform.tfvars에 적는다 (저장소에 올리지 않는다. 예시는 terraform.tfvars.example)
variable "azure_vpn_gateway_ip" {
  description = "Azure VPN Gateway의 공인 IP. azure/core 를 먼저 apply한 뒤 받는다. 넣지 않으면 AWS 쪽 게이트웨이(aws_vpn_gateway.this)만 -target 으로 만들 수 있고, 연결은 만들 수 없다"
  type        = string
  default     = null

  validation {
    condition     = var.azure_vpn_gateway_ip == null ? true : can(regex("^([0-9]{1,3}\\.){3}[0-9]{1,3}$", var.azure_vpn_gateway_ip)) && can(cidrhost("${var.azure_vpn_gateway_ip}/32", 0))
    error_message = "IPv4 주소 하나를 넣는다. 예: 20.200.1.10"
  }

  # 잘못된 주소를 넣으면 VPN 이 엉뚱한 곳을 향한다. 인터넷에서 쓰는 주소만 받는다
  # 순서대로 0.0.0.0/8, 사설 3개, 통신사 공유 대역, 루프백, 링크 로컬, 멀티캐스트와 예약 대역
  validation {
    condition = var.azure_vpn_gateway_ip == null ? true : alltrue([
      for cidr in ["0.0.0.0/8", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16", "224.0.0.0/3"] :
      try(cidrhost("${var.azure_vpn_gateway_ip}/${split("/", cidr)[1]}", 0) != split("/", cidr)[0], false)
    ])
    error_message = "공인 IP가 아니다. 사설, 루프백, 링크 로컬, 예약 대역은 넣을 수 없다."
  }
}
