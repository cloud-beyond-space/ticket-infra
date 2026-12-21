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
# plan 출력(PR 댓글 · 잡 로그)에 주소가 찍히지 않게 sensitive로 둔다
variable "key_vault_allowed_ips" {
  type      = list(string)
  sensitive = true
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

# AWS Lambda → Azure(Key Vault · Blob) 쓰기용 신분 (main-identity-aws.tf). AWS 값이 정해지면 켠다
variable "aws_identity" {
  type = object({
    enabled = optional(bool, false)

    # AWS 계정의 아웃바운드 ID 페더레이션 발급자 URL (aws iam get-outbound-web-identity-federation-info)
    # 예: https://<계정별 고유 ID>.tokens.sts.global.api.aws
    issuer_url = optional(string, "")

    # 대상별 { 용도 이름 => Lambda 실행 역할 ARN }. 대상마다 관리 ID가 따로 생긴다
    #   key_vault: Secrets Manager → Key Vault Lambda. 예: { secrets-sync = "arn:aws:iam::<계정>:role/<역할>" }
    #   storage  : S3 → Blob Lambda
    role_arns = optional(object({
      key_vault = optional(map(string), {})
      storage   = optional(map(string), {})
    }), {})
  })
  default = {}

  validation {
    condition     = !var.aws_identity.enabled || (startswith(var.aws_identity.issuer_url, "https://") && !endswith(var.aws_identity.issuer_url, "/") && length(var.aws_identity.role_arns.key_vault) + length(var.aws_identity.role_arns.storage) > 0)
    error_message = "aws_identity.enabled = true 이면 issuer_url(https://…, 끝에 / 없음)과 role_arns(key_vault · storage 합쳐 1개 이상)가 필요하다."
  }

  validation {
    condition = alltrue([
      for k, v in merge(var.aws_identity.role_arns.key_vault, var.aws_identity.role_arns.storage) :
      can(regex("^[a-zA-Z0-9][a-zA-Z0-9_-]*$", k)) && can(regex("^arn:aws[a-z-]*:iam::[0-9]{12}:role/.+$", v))
    ])
    error_message = "role_arns 의 키는 영숫자 · - · _ 만, 값은 IAM 역할 ARN(arn:aws:iam::<계정>:role/<이름>)이어야 한다. assumed-role 세션 ARN이 아니다."
  }

  validation {
    condition     = length(var.aws_identity.role_arns.key_vault) <= 20 && length(var.aws_identity.role_arns.storage) <= 20
    error_message = "관리 ID 하나에 페더레이션 자격 증명은 20개까지다."
  }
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
