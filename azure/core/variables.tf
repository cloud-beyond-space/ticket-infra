variable "env" {
  type = string
}

variable "infra_aks_version" {
  type = string
}

# AKS 컨트롤 플레인 요금제. Free: SLA 없음(개발용) · Standard: 99.95% SLA(운영용)
variable "infra_aks_sku_tier" {
  type = string

  validation {
    condition     = contains(["Free", "Standard"], var.infra_aks_sku_tier)
    error_message = "Free 또는 Standard만 쓸 수 있다. Premium은 support_plan(AKSLongTermSupport)도 함께 바꿔야 한다."
  }
}

# 노드 풀 크기. 환경마다 env.{env}.tfvars 에서 지정한다
#   system: 클러스터 구성 요소(CoreDNS · AGIC · Argo CD). B 시리즈는 쓸 수 없다
#   user  : 앱 Pod(frontend · backend)
variable "infra_aks_node_pool" {
  type = object({
    system = object({
      vm_size   = string       # 노드 VM 크기
      min_count = number       # 오토스케일러 최소 노드 수
      max_count = number       # 오토스케일러 최대 노드 수
      max_surge = string       # 업그레이드할 때 임시로 더 띄우는 노드 수 (예: "33%", "1")
      zones     = list(string) # 가용 영역
    })
    user = object({
      vm_size   = string
      min_count = number
      max_count = number
      max_surge = string
      zones     = list(string)
    })
  })
}

# 클러스터 관리자(kubectl) · Key Vault 비밀 관리자로 지정할 Entra ID 주체의 object ID
variable "infra_aks_admin_object_ids" {
  type = list(string)
}

# Application Gateway. sku: Standard_v2(WAF 없음) · WAF_v2
variable "infra_appgw" {
  type = object({
    sku          = string
    min_capacity = number
    max_capacity = number
    zones        = list(string)
  })

  validation {
    condition     = contains(["Standard_v2", "WAF_v2"], var.infra_appgw.sku)
    error_message = "Standard_v2 또는 WAF_v2만 쓸 수 있다."
  }
}

# Application Gateway HTTPS 인증서(선택). 둘 다 비우면 HTTP만 쓴다
#   key_vault_id       : 인증서를 둔 Key Vault의 리소스 ID. core의 Key Vault가 아니라 따로 오래 두는 볼트
#   key_vault_secret_id: 버전 없는 비밀 ID. 예) https://<볼트 이름>.vault.azure.net/secrets/<인증서 이름>
variable "infra_appgw_tls" {
  type = object({
    key_vault_id        = optional(string)
    key_vault_secret_id = optional(string)
  })
  default = {}
}

variable "infra_log_analytics_retention_days" {
  type = number
}

# Site-to-Site VPN (AWS ↔ Azure). 정적 경로 · IKEv2 · 터널 2개. VPN Gateway는 만드는 데 30~45분 걸린다
variable "infra_vpn" {
  type = object({
    enabled    = bool
    sku        = string       # VpnGw1AZ ~ VpnGw5AZ
    generation = string       # Generation1 · Generation2 (VpnGw1AZ는 Generation1만)
    aws_cidrs  = list(string) # AWS VPC 대역 (정적 경로)
  })

  validation {
    condition     = can(regex("^VpnGw[1-5]AZ$", var.infra_vpn.sku))
    error_message = "영역 중복 SKU(VpnGw1AZ ~ VpnGw5AZ)만 쓴다."
  }

  validation {
    condition     = alltrue([for c in var.infra_vpn.aws_cidrs : can(cidrhost(c, 0))]) && length(var.infra_vpn.aws_cidrs) > 0
    error_message = "aws_cidrs 에 AWS VPC 대역(CIDR)을 하나 이상 적는다."
  }
}

# AWS 터널 바깥 IP. AWS VPN 연결을 만든 뒤 채운다(비어 있으면 VPN Gateway만 만든다)
# 키: t1 · t2 (AWS VPN 연결의 터널 1 · 2)
variable "infra_vpn_aws_tunnel_ips" {
  type    = map(string)
  default = {}

  validation {
    condition     = alltrue([for k in keys(var.infra_vpn_aws_tunnel_ips) : contains(["t1", "t2"], k)])
    error_message = "키는 t1 · t2 만 쓸 수 있다."
  }
}

# 터널별 사전 공유 키(PSK). 비밀이므로 tfvars에 적지 않고 환경 변수로 넘긴다
#   export TF_VAR_infra_vpn_shared_keys='{"t1":"...","t2":"..."}'
variable "infra_vpn_shared_keys" {
  type      = map(string)
  default   = {}
  sensitive = true
}

# DNS Private Resolver 인바운드 엔드포인트. AWS가 VPN 너머로 Azure 사설 이름(Key Vault · Blob · MySQL)을 풀 때만 필요하다
# 인바운드 엔드포인트 하나에 월 약 $180
variable "infra_dns_resolver" {
  type = object({
    enabled = bool
  })
}

# Azure Database for MySQL Flexible Server
variable "data_mysql" {
  type = object({
    sku_name              = string # B_Standard_B1ms(Burstable) · GP_Standard_D2ds_v4(General Purpose) …
    storage_size_gb       = number # 20 ~ 16384
    backup_retention_days = number # 1 ~ 35
    zone                  = string
    high_availability     = bool # true면 다른 영역에 대기 서버(ZoneRedundant). 요금이 두 배

    # binlog 보관 시간(초). 페일백(Azure → AWS data-out 복제) 때 AWS가 따라잡을 수 있는 기간. 기본 3일
    binlog_expire_logs_seconds = optional(number, 259200)
  })
}

# MySQL 복제 경보(복제 지연 · IO 스레드 · SQL 스레드). 복제를 걸어 둔 대기 상태에서만 켠다
variable "data_mysql_alert" {
  type = object({
    enabled               = optional(bool, false)
    lag_threshold_seconds = optional(number, 300) # 5분 평균 복제 지연(초)이 이 값을 넘으면 경보
  })
  default = {}
}

# 경보 메일 수신 주소. 저장소에 적지 않고 환경 변수로 넘긴다(비어 있으면 경보만 뜨고 메일은 안 간다)
#   export TF_VAR_data_alert_emails='["..."]'
variable "data_alert_emails" {
  type    = list(string)
  default = []
}

# AWS Lambda → Azure(Key Vault · Blob) 쓰기용 신분. AWS 계정의 발급자 URL · Lambda 역할 ARN을 받은 뒤에 켠다
#   issuer_url: aws iam get-outbound-web-identity-federation-info 의 발급자. https://<계정별 ID>.tokens.sts.global.api.aws (끝에 / 없음)
#   role_arns : 대상(key_vault · storage)별 { 용도 이름 => Lambda 실행 역할 ARN } (대상마다 최대 20개)
#               대상마다 관리 ID가 따로 생긴다. 비밀 동기화 Lambda는 key_vault, 파일 동기화 Lambda는 storage 에 넣는다
variable "data_aws_identity" {
  type = object({
    enabled    = optional(bool, false)
    issuer_url = optional(string, "")
    role_arns = optional(object({
      key_vault = optional(map(string), {})
      storage   = optional(map(string), {})
    }), {})
  })
  default = {}
}

# Azure Managed Redis
variable "data_redis" {
  type = object({
    sku_name                  = string # Balanced_B0(0.5GB) · Balanced_B1(1GB) …
    high_availability_enabled = bool   # false면 노드 1개(복제본 없음). 바꾸면 새로 만들어진다
  })
}

# Key Vault 방화벽에서 허용할 공용 IP(terraform 실행 PC · CI). 클러스터는 Private Endpoint로 접근한다
# plan 출력(PR 댓글 · 잡 로그)에 주소가 찍히지 않게 sensitive로 둔다
variable "data_key_vault_allowed_ips" {
  type      = list(string)
  sensitive = true
}

# 삭제 보호. 켜면 보존 기간(7일)이 지나기 전에는 같은 이름으로 다시 만들 수 없다
variable "data_key_vault_purge_protection_enabled" {
  type = bool
}

# Azure Functions Flex Consumption
variable "integration_func" {
  type = object({
    maximum_instance_count = number
    instance_memory_in_mb  = number # 512 · 2048 · 4096
  })
}

# Event Grid 구독(Key Vault · Blob → 함수). 함수 코드(infra-azure/functions)를 배포한 뒤에 켠다
# 구독을 만들 때 Event Grid가 함수 이름을 확인하므로 함수가 없으면 apply가 실패한다
variable "integration_event_subscription" {
  type = object({
    enabled = bool
  })
  default = {
    enabled = false
  }
}

# 동기화 범위. AWS 팀과 맞춘 값이어야 한다(functions/README.md)
#   key_vault_prefix   : 이 접두사로 시작하는 Key Vault 비밀만 AWS로 보낸다. 비울 수 없다
#                        Azure 전용 비밀(mysql-admin-password · db-owner-password · db-app-password · redis-password)과 겹치지 않게 한다
#   aws_secret_prefix  : Secrets Manager 이름 앞에만 붙는 접두사
#   blob_delete_enabled: Blob 삭제를 S3로 전파할지. AWS가 주 사이트인 동안은 false, 전환(Azure가 주) 뒤에 true
variable "integration_sync" {
  type = object({
    key_vault_prefix    = optional(string, "ticketing--")
    aws_secret_prefix   = optional(string, "")
    blob_delete_enabled = optional(bool, false)
  })
  default = {}
}

# 함수 → AWS 인증용 Entra 앱 등록. apply하는 주체에게 앱 등록 권한(Application Developer 등)이 있어야 한다
variable "integration_aws_federation" {
  type = object({
    enabled = bool
  })
  default = {
    enabled = false
  }
}

# 동기화 대상 AWS 값. AWS 팀에게 받아 채운다(비밀이 아니다). 함수 앱 설정으로 들어간다
variable "integration_aws" {
  type = object({
    region           = optional(string, "")
    role_arn         = optional(string, "") # 함수가 맡을 IAM 역할
    secrets_endpoint = optional(string, "") # Secrets Manager VPC 엔드포인트 URL (VPN 경유)
    s3_endpoint      = optional(string, "") # S3 엔드포인트 URL
    s3_bucket        = optional(string, "")
  })
  default = {}
}

# 자동 장애 전환 함수(Failover). Route 53 헬스 체크 경보 → SNS → 이 함수 → MySQL 복제 해제 · Argo CD 경로 전환
#   dry_run 이 true(기본)면 확인만 하고 아무것도 바꾸지 않는다. 승격은 되돌릴 수 없으므로 AWS 팀과 경보 조건을 맞춘 뒤에만 false 로 바꾼다
variable "integration_failover" {
  type = object({
    dry_run        = optional(bool, true)
    sns_topic_arns = optional(list(string), [])
    alarm_names    = optional(list(string), [])
  })
  default = {}
}

# App Gateway 502 오류 페이지 주소 (DR 팀 추가). azure/dr-switch 의 terraform output maintenance_url
variable "dr_appgw_error_page_url" {
  type    = string
  default = null
}
