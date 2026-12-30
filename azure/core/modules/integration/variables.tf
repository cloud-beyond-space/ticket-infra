variable "namespace" {
  type = string
}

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

variable "func_subnet_id" {
  type = string
}

variable "func" {
  type = object({
    maximum_instance_count = number
    instance_memory_in_mb  = number
  })
}

# 함수 배포 패키지 · 런타임 상태 · 전환 기록을 둘 Storage (data 모듈)
variable "storage" {
  type = object({
    id            = string
    name          = string
    blob_endpoint = string
  })
}

# 자동 장애 전환 함수(Failover). functions/README.md 의 "장애 전환 함수"
variable "failover" {
  type = object({
    # true(기본)면 함수가 검증 · 확인만 하고 아무것도 바꾸지 않는다. 실제 전환은 false 일 때만
    dry_run = optional(bool, true)

    # 허용할 SNS 토픽 ARN(us-east-1). 비어 있으면 함수가 모든 요청을 거부한다
    sns_topic_arns = optional(list(string), [])

    # 허용할 CloudWatch 경보 이름. 비어 있으면 토픽의 모든 경보
    alarm_names = optional(list(string), [])
  })
  default = {}
}

# 장애 전환 함수가 MySQL 관리자 비밀번호를 읽을 Key Vault (data 모듈)
variable "key_vault" {
  type = object({
    id  = string
    uri = string
  })
}

# 장애 전환 함수가 복제를 끊을 MySQL (관리자 비밀번호는 Key Vault의 mysql-admin-password 에서 읽는다)
variable "mysql" {
  type = object({
    host  = string
    admin = string
  })
}

# 장애 전환 함수가 Argo CD Application을 바꿀 AKS API 서버
variable "aks" {
  type = object({
    fqdn                   = string
    cluster_ca_certificate = string
  })
}

# 붙일 관리 ID (global이 만든다)
variable "identity" {
  type = object({
    id           = string
    client_id    = string
    principal_id = string
  })
}
