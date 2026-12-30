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

# 관리형 Prometheus로 AKS 지표 수집. prometheus 스택을 먼저 apply한다
# 수집 Pod가 메모리를 약 1.7Gi 요청한다. 노드 여유를 확인하고 켠다(docs/prometheus-setup.md)
variable "infra_aks_monitor_metrics_enabled" {
  type    = bool
  default = false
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

# WAF 설정(sku가 WAF_v2일 때만 쓴다)
#   mode           : Detection(기록만) · Prevention(차단). 처음 켤 때는 Detection으로 정상 요청이 걸리는지 본 뒤 바꾼다
#   allowed_hosts  : 받아 줄 Host(서비스 도메인). 비우면 Host를 보지 않는다. 도메인을 바꾸면 같이 바꾼다(안 바꾸면 모두 403)
#   rate_limit     : 같은 IP에서 5분 동안 허용하는 요청 수. 기본값은 CloudFront WAF와 같다
#   auth_rate_limit: 로그인 · 가입 경로에 같은 IP에서 1분 동안 허용하는 요청 수
variable "infra_appgw_waf" {
  type = object({
    mode            = optional(string, "Prevention")
    allowed_hosts   = optional(list(string), [])
    rate_limit      = optional(number, 2000)
    auth_rate_limit = optional(number, 30)
  })
  default = {}

  validation {
    condition     = contains(["Detection", "Prevention"], var.infra_appgw_waf.mode)
    error_message = "mode는 Detection 또는 Prevention이어야 한다."
  }

  validation {
    condition     = alltrue([for n in [var.infra_appgw_waf.rate_limit, var.infra_appgw_waf.auth_rate_limit] : n >= 1 && n <= 5000])
    error_message = "rate_limit · auth_rate_limit은 1 ~ 5000 이어야 한다."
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

# Point-to-Site VPN (팀원 PC → Azure 사설망). 위 VPN Gateway에 설정만 더한다(게이트웨이를 새로 만들지 않는다)
# DR 실행 VM(dr-control-plane)의 dr-watch 화면을 인터넷에 내놓지 않고 볼 때 쓴다
# 로그인은 Microsoft Entra ID(팀 계정), 터널은 OpenVPN. infra_vpn.enabled 가 false 면 켜도 만들어지지 않는다
variable "infra_vpn_p2s" {
  type = object({
    enabled       = bool
    address_space = list(string) # 접속한 PC가 받는 대역. VNet · AWS VPC · AKS Pod · Service 대역과 겹치면 안 된다
  })

  validation {
    condition     = alltrue([for c in var.infra_vpn_p2s.address_space : can(cidrhost(c, 0))]) && length(var.infra_vpn_p2s.address_space) > 0
    error_message = "address_space 에 접속 대역(CIDR)을 하나 이상 적는다."
  }
}

# DNS Private Resolver 인바운드 엔드포인트. AWS가 VPN 너머로 Azure 사설 이름(MySQL)을 풀 때만 필요하다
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
    high_availability     = bool # true면 같은 영역에 대기 서버(SameZone). Burstable은 안 된다. 요금이 두 배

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

# MySQL 장기 보관(주간 덤프)용 Storage 계정. bootstrap-blob 이 만든 것(terraform output data 의 storage_account_id)
# 비우면(null) Private Endpoint · 관리 ID를 만들지 않는다
variable "data_mysql_longterm_data_storage_account_id" {
  type    = string
  default = null
}

# Azure Managed Redis
variable "data_redis" {
  type = object({
    sku_name                  = string # Balanced_B0(0.5GB) · Balanced_B1(1GB) …
    high_availability_enabled = bool   # false면 노드 1개(복제본 없음). 바꾸면 새로 만들어진다
  })
}

# dr/ 스크립트(pilot.sh · backup-strategy.sh)가 -var 로 넘긴다. 받기만 하고 쓰지 않는다
# Key Vault 허용 IP 목록은 terraform 이 건드리지 않는다(modules/data/main-keyvault.tf 의 ignore_changes)
variable "data_key_vault_allowed_ips" {
  type      = list(string)
  default   = []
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

# App Gateway 502 오류 페이지 주소 (DR 팀 추가)
#   null(기본): azure/dr-switch 의 state에서 maintenance_url 을 읽는다. dr-switch 를 먼저 apply해야 한다
#   "":         설정하지 않는다 (dr-switch 가 없는 환경, dr-switch 를 먼저 지운 뒤의 destroy)
#   주소:       그 주소를 그대로 쓴다
variable "dr_appgw_error_page_url" {
  type    = string
  default = null
}
