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

# Key Vault에 비밀을 쓰고 관리할 Entra ID 주체 (terraform 실행 주체 포함)
variable "admin_object_ids" {
  type = list(string)
}

# Key Vault 방화벽에서 허용할 공용 IP (terraform을 실행하는 PC · CI). 비어 있으면 비밀 쓰기가 실패한다
variable "key_vault_allowed_ips" {
  type = list(string)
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
    high_availability     = bool # true면 ZoneRedundant 대기 서버를 둔다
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
