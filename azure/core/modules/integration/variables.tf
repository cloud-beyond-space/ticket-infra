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

# 배포 패키지 · 함수 런타임 상태를 둘 Storage (data 모듈)
variable "storage" {
  type = object({
    id             = string
    name           = string
    blob_endpoint  = string
    sync_container = string # AWS S3와 동기화하는 컨테이너
  })
}

variable "func" {
  type = object({
    maximum_instance_count = number
    instance_memory_in_mb  = number
  })
}

# 동기화할 Key Vault (data 모듈)
variable "key_vault" {
  type = object({
    id  = string
    uri = string
  })
}

# Event Grid 구독(→ 함수). 함수 코드를 배포한 뒤에 켠다 (main-eventgrid.tf)
variable "event_subscription" {
  type = object({
    enabled = bool
  })
  default = {
    enabled = false
  }
}

# 동기화 범위. AWS 팀과 맞춘 값이어야 한다(functions/README.md 의 되돌이 방지 약속 · 이름 규칙)
variable "sync" {
  type = object({
    # 이 접두사로 시작하는 Key Vault 비밀만 AWS로 보낸다. Azure 전용 비밀(mysql-admin-password · db-*-password · redis-password)과 겹치면 안 된다
    key_vault_prefix = optional(string, "ticketing--")

    # Secrets Manager 이름 앞에만 붙는 접두사(없으면 빈 값)
    aws_secret_prefix = optional(string, "")

    # Blob 삭제를 S3로 전파할지. AWS가 주 사이트인 동안은 끈다(늦게 도착한 삭제 이벤트가 S3의 새 객체를 지우지 않게)
    blob_delete_enabled = optional(bool, false)
  })
  default = {}

  validation {
    condition     = can(regex("^[0-9A-Za-z]([0-9A-Za-z-]*)$", var.sync.key_vault_prefix))
    error_message = "sync.key_vault_prefix 는 비울 수 없다(비우면 볼트의 모든 비밀이 AWS로 넘어간다). 영숫자로 시작하고 영숫자 · - 만 쓴다."
  }

  validation {
    condition     = can(regex("^[0-9A-Za-z/_+=.@-]*$", var.sync.aws_secret_prefix))
    error_message = "sync.aws_secret_prefix 에는 Secrets Manager 이름에 쓸 수 있는 문자(영숫자 · /_+=.@-)만 쓴다."
  }
}

# 함수 → AWS 인증용 Entra 앱 등록 (main-aws-federation.tf)
variable "aws_federation" {
  type = object({
    enabled = bool
  })
  default = {
    enabled = false
  }
}

# 동기화 대상 AWS 값. AWS 팀에게 받아 채운다(비밀이 아니다)
variable "aws" {
  type = object({
    region           = optional(string, "")
    role_arn         = optional(string, "") # 함수가 맡을 IAM 역할
    secrets_endpoint = optional(string, "") # Secrets Manager 엔드포인트 URL(VPN 너머 VPC 엔드포인트)
    s3_endpoint      = optional(string, "") # S3 엔드포인트 URL
    s3_bucket        = optional(string, "")
  })
  default = {}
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
