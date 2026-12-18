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

# ---- DR 팀 추가 (main-dr-gate.tf) ----

variable "dr_azure_health_check" {
  description = "보조 레코드(Azure)에 붙일 상태 확인. 비워 두면 붙이지 않는다(보조는 늘 정상 취급). path는 Azure 앱이 DB 승격 뒤에만 200을 주는 경로여야 한다. azure_appgw_ip 가 있어야 만든다"
  type = object({
    path = optional(string, "/healthz")
  })
  default = null
}

variable "dr_switch" {
  description = "스위치 파일 상태 확인. host는 azure/dr-switch 의 output web_host. 비워 두면 스위치 없이 기존처럼 AWS 원본만 본다"
  type = object({
    host          = string
    path          = optional(string, "/aws-allowed.txt")
    search_string = optional(string, "ALLOW")
  })
  default = null
}

# DR 점검 페이지 (main-dr-maintenance.tf). null 이면 만들지 않는다
#   dr_maintenance = {}  → 기본값으로 켬
variable "dr_maintenance" {
  type = object({
    error_codes           = optional(list(number), [502, 504]) # 503은 앱이 정상으로 쓰는 응답이라 기본에서 뺐다
    error_caching_min_ttl = optional(number, 10)
    connection_timeout    = optional(number, 3)
    connection_attempts   = optional(number, 2)
  })
  default = null
}

# AWS 원본 상태 확인 경로 (DR 팀 추가). null 이면 locals 의 /healthz(frontend 고정 응답) 그대로
#   "/api/health/writable" : backend가 DB에 쓸 수 있을 때만 200 (앱 커밋 2a1267b)
variable "dr_origin_health_path" {
  type    = string
  default = null
}
