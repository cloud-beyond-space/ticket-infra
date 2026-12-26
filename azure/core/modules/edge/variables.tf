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

# HTTPS 인증서(선택). 둘 다 null이면 인증서 없이 HTTP만 쓴다
# key_vault_id       : 인증서가 든 Key Vault의 리소스 ID. core의 Key Vault가 아닌 따로 오래 두는 볼트
#                      (App Service Certificate는 볼트에 삭제 잠금을 걸어 core와 같이 지울 수 없다)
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
