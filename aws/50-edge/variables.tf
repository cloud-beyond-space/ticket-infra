variable "domain" {
  description = "서비스 도메인의 최상위 이름. 이 이름으로 Route 53 호스팅 영역을 만든다. 예: example.com"
  type        = string
}

variable "azure_appgw_ip" {
  description = "Azure Application Gateway의 공인 IP. 장애 조치 때 DNS가 이 주소로 바뀐다. 비워 두면 보조 레코드를 만들지 않는다 (Azure가 준비되기 전)"
  type        = string
  default     = null

  validation {
    condition     = var.azure_appgw_ip == null || can(cidrhost("${var.azure_appgw_ip}/32", 0))
    error_message = "IPv4 주소 하나를 넣는다. 예: 20.200.1.20"
  }
}

variable "alert_email" {
  description = "리전 장애 알림을 받을 이메일. apply 뒤 받은 편지함에서 구독 확인을 눌러야 한다. 비워 두면 구독을 만들지 않는다"
  type        = string
  default     = null
}

variable "azure_acme_challenge" {
  description = "Azure 쪽에서 같은 서비스 주소의 인증서를 발급받을 때 쓰는 DNS 검증 값(TXT). Azure 담당이 준다. 비워 두면 레코드를 만들지 않는다"
  type        = string
  default     = null
}
