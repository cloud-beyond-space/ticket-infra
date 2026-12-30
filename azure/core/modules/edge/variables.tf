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

variable "subnet_id" {
  type = string
}

# sku         : Standard_v2 · WAF_v2
# min_capacity: 자동 확장 최소 인스턴스(0이면 트래픽이 없을 때 고정 요금만)
variable "appgw" {
  type = object({
    sku          = string
    min_capacity = number
    max_capacity = number
    zones        = list(string)
  })
}

# WAF 설정(sku가 WAF_v2일 때만 쓴다)
#   mode           : Detection(기록만) · Prevention(차단). 처음 켤 때는 Detection으로 정상 요청이 걸리는지 본 뒤 바꾼다
#   allowed_hosts  : 받아 줄 Host(서비스 도메인). 비우면 Host를 보지 않는다. 도메인을 바꾸면 같이 바꾼다(안 바꾸면 모두 403)
#   rate_limit     : 같은 IP에서 5분 동안 허용하는 요청 수. 기본값은 CloudFront WAF와 같다
#   auth_rate_limit: 로그인 · 가입 경로에 같은 IP에서 1분 동안 허용하는 요청 수
variable "appgw_waf" {
  type = object({
    mode            = optional(string, "Prevention")
    allowed_hosts   = optional(list(string), [])
    rate_limit      = optional(number, 2000)
    auth_rate_limit = optional(number, 30)
  })
  default = {}

  validation {
    condition     = contains(["Detection", "Prevention"], var.appgw_waf.mode)
    error_message = "mode는 Detection 또는 Prevention이어야 한다."
  }

  validation {
    condition     = alltrue([for n in [var.appgw_waf.rate_limit, var.appgw_waf.auth_rate_limit] : n >= 1 && n <= 5000])
    error_message = "rate_limit · auth_rate_limit은 1 ~ 5000 이어야 한다."
  }
}

# HTTPS 인증서(선택). 둘 다 null이면 인증서 없이 HTTP만 쓴다
# key_vault_id       : 인증서가 든 Key Vault의 리소스 ID. core의 Key Vault가 아닌 따로 오래 두는 볼트
#                      (core를 지웠다 만들어도 인증서는 남아야 한다. Let's Encrypt는 같은 이름으로 발급할 수 있는 횟수에 한도가 있다)
# key_vault_secret_id: 버전 없는 비밀 ID. 예) https://<볼트 이름>.vault.azure.net/secrets/<인증서 이름>
#                      버전이 없어야 Application Gateway가 4시간마다 새 버전을 가져온다
variable "appgw_tls" {
  type = object({
    key_vault_id        = optional(string)
    key_vault_secret_id = optional(string)
  })
  default = {}

  validation {
    condition     = (var.appgw_tls.key_vault_id == null) == (var.appgw_tls.key_vault_secret_id == null)
    error_message = "key_vault_id와 key_vault_secret_id는 둘 다 주거나 둘 다 비운다."
  }

  validation {
    condition     = var.appgw_tls.key_vault_secret_id == null || can(regex("^https://[^/]+/secrets/[^/]+/?$", var.appgw_tls.key_vault_secret_id))
    error_message = "key_vault_secret_id는 버전 없는 비밀 ID여야 한다. 예) https://<볼트 이름>.vault.azure.net/secrets/<인증서 이름>"
  }
}

# 게이트웨이 단위 사용자 지정 오류 페이지 (DR 팀 추가). 키: HttpStatus502 · HttpStatus403, 값: 공개 HTML 주소
# 리스너 단위가 아니라 게이트웨이 단위로 둔다. 리스너는 AGIC가 다시 만들어 리스너 설정은 지워진다
variable "custom_error_pages" {
  type    = map(string)
  default = {}
}

# 붙일 관리 ID (global이 만든다)
variable "identity" {
  type = object({
    id           = string
    client_id    = string
    principal_id = string
  })
}
