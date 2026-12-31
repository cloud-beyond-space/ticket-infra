variable "namespace" {
  type = string
}

# 전역 고유 이름에 쓰는 짧은 이름 (예: otuticket-dev-ab12)
variable "short_name" {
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

# mysql · pe
variable "subnet_id" {
  type = map(string)
}

# key_vault · redis · blob · mysql
variable "private_dns_zone_id" {
  type = map(string)
}

# 이 VNet 의 NAT 게이트웨이 공인 IP. Key Vault 를 만들 때 허용 IP 목록에 넣는다
variable "key_vault_nat_ip" {
  type = string
}

variable "key_vault_purge_protection_enabled" {
  type = bool
}

variable "mysql" {
  type = object({
    sku_name              = string # B_Standard_B1ms · GP_Standard_D2ds_v4 …
    storage_size_gb       = number
    backup_retention_days = number
    zone                  = string
    high_availability     = bool # true면 SameZone 대기 서버를 둔다

    # binlog 보관 시간(초). 페일백(data-out 복제)용. 기본 3일
    binlog_expire_logs_seconds = optional(number, 259200)
  })
}

variable "redis" {
  type = object({
    sku_name                  = string # Balanced_B0 · Balanced_B1 …
    high_availability_enabled = bool
  })
}

# backend Pod의 워크로드 ID 연결 대상
variable "aks_oidc_issuer_url" {
  type = string
}

# MySQL 복제 경보 (main-alert.tf). 복제를 걸어 둔 대기 상태에서만 켠다
variable "mysql_alert" {
  type = object({
    enabled               = optional(bool, false)
    lag_threshold_seconds = optional(number, 300)
  })
  default = {}
}

# 경보 메일을 받을 주소. 저장소에 적지 않으려면 TF_VAR 환경 변수로 넘긴다
variable "alert_emails" {
  type    = list(string)
  default = []
}

# MySQL 장기 보관(주간 덤프)용 Storage 계정. null이면 main-mysql-longterm-data.tf 의 리소스를 만들지 않는다
variable "mysql_longterm_data_storage_account_id" {
  type    = string
  default = null
}

# 붙일 관리 ID (global이 만든다). 키: backend · mysql_longterm_data
variable "identity" {
  type = map(object({
    id           = string
    client_id    = string
    principal_id = string
  }))
}
