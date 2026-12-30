# core 의 dev 크기와 옵션. 비밀 값이 없어서 git 에 올리고, 로컬과 core 워크플로가 같이 읽는다
# 여기에 두지 않는 값
#   관리자 object ID · Key Vault 허용 IP: 로컬은 terraform.tfvars, GitHub 는 secret
#   VPN 사전 공유 키: 환경 변수 TF_VAR_infra_vpn_shared_keys

env = "dev"

# ───── AKS ─────
# 지역에서 지원하는 버전 확인: az aks get-versions --location koreacentral -o table
infra_aks_version = "1.34"

# 개발: SLA 없음
infra_aks_sku_tier = "Free"

# 클러스터 지표를 Azure Monitor(관리형 Prometheus)로 보낸다. bootstrap-monitor-prometheus 가 받는다
infra_aks_monitor_metrics_enabled = true

# 개발은 가장 작은 크기. system은 B 시리즈를 쓸 수 없어 D2als_v6(2 vCPU · 4GB)
infra_aks_node_pool = {
  system = {
    vm_size   = "Standard_D2als_v6"
    min_count = 1
    max_count = 2
    max_surge = "1"
    zones     = ["1", "2", "3"]
  }
  user = {
    vm_size   = "Standard_B2als_v2" # 2 vCPU · 4GB, 버스트형
    min_count = 1
    max_count = 3
    max_surge = "1"
    zones     = ["1", "2", "3"]
  }
}

# ───── App Gateway ─────
# 전환 뒤에는 CloudFront WAF를 거치지 않으므로 게이트웨이에 WAF를 둔다(WAF_v2). 트래픽이 없으면 인스턴스 0
infra_appgw = {
  sku          = "WAF_v2"
  min_capacity = 0
  max_capacity = 2
  zones        = ["1", "2", "3"]
}

# WAF: 서비스 도메인이 아닌 Host(공인 IP 직접 접속)를 막고, IP별 요청 수를 제한한다
# 처음에는 Detection(기록만)으로 예매 흐름이 걸리지 않는지 본 뒤 Prevention(차단)으로 바꾼다
infra_appgw_waf = {
  mode          = "Detection"
  allowed_hosts = ["ticket.nyannyanpunch.cloud"]
}

# HTTPS 인증서. cert 가 Let's Encrypt 로 발급해 인증서 전용 Key Vault에 넣은 것(terraform output appgw_tls)
infra_appgw_tls = {
  key_vault_id        = "/subscriptions/253d5695-ca9f-4fd2-9605-e6a4f2330993/resourceGroups/OverTheUniverse-TicketService-rg-tfstate/providers/Microsoft.KeyVault/vaults/kv-otu-ticket-cert"
  key_vault_secret_id = "https://kv-otu-ticket-cert.vault.azure.net/secrets/ticket-tls" # 버전 없이(갱신하면 게이트웨이가 새 버전을 읽는다)
}

# ───── 로그 · 네트워크 ─────
infra_log_analytics_retention_days = 30

# Site-to-Site VPN (AWS ↔ Azure). 개발은 가장 작은 영역 중복 SKU
infra_vpn = {
  enabled    = true
  sku        = "VpnGw1AZ"
  generation = "Generation1"
  aws_cidrs  = ["10.0.0.0/16"] # AWS VPC
}

# Point-to-Site VPN (팀원 PC → Azure 사설망). DR 실행 VM의 dr-watch 화면을 볼 때 켠다. 위 게이트웨이에 설정만 더한다
# 대역은 VNet(172.16.0.0/16) · AWS VPC(10.0.0.0/16) · AKS Pod · Service(192.168.0.0/16)와 겹치지 않는 것
infra_vpn_p2s = {
  enabled       = false
  address_space = ["172.30.0.0/24"]
}

# AWS VPN 터널 바깥 IP. AWS 쪽 VPN 연결을 다시 만들면 바뀐다(PSK는 TF_VAR_infra_vpn_shared_keys 환경 변수로)
infra_vpn_aws_tunnel_ips = {
  t1 = "3.39.166.14"
  t2 = "43.202.135.67"
}

# DNS Private Resolver 인바운드 엔드포인트(고정 IP 172.16.3.4). AWS → Azure 이름 풀이(VPN 경유)에만 필요하다
# 인바운드 엔드포인트 하나에 월 약 $180. VPN을 쓰지 않으면 끈다
infra_dns_resolver = {
  enabled = true
}

# ───── 데이터 ─────
data_mysql = {
  sku_name              = "B_Standard_B1ms" # 1 vCPU · 2GB, 버스트형
  storage_size_gb       = 20
  backup_retention_days = 7
  zone                  = "2" # Korea Central MySQL Flexible은 영역 1 미제공(2 · 3만)
  high_availability     = false

  binlog_expire_logs_seconds = 86400 # 1일. 개발은 저장 공간(20GB)을 아낀다
}

# MySQL 복제 경보(지연 · IO 스레드 · SQL 스레드). 수신 주소는 TF_VAR_data_alert_emails 환경 변수로 넘긴다
# 먼저 할 일: mysql-replication-start.sh 로 RDS 복제를 건다. 전환(복제 해제) 뒤에는 다시 끈다
data_mysql_alert = {
  enabled               = false
  lag_threshold_seconds = 600
}

# MySQL 장기 보관용 Storage 계정 ID. bootstrap-blob 의 terraform output data
data_mysql_longterm_data_storage_account_id = "/subscriptions/253d5695-ca9f-4fd2-9605-e6a4f2330993/resourceGroups/OverTheUniverse-TicketService-rg-blob/providers/Microsoft.Storage/storageAccounts/stotuticketlongtermdata"

data_redis = {
  sku_name                  = "Balanced_B0" # 0.5GB
  high_availability_enabled = true
}

data_key_vault_purge_protection_enabled = false

# ───── 함수 앱 ─────
integration_func = {
  maximum_instance_count = 40
  instance_memory_in_mb  = 2048
}

# 자동 장애 전환 함수. 먼저 할 일: 함수 코드 배포, AWS 팀에게 SNS 토픽 ARN(us-east-1) · 경보 이름 받기
integration_failover = {
  dry_run        = true # 실제 전환은 false. AWS 팀과 경보 조건을 확인한 뒤에만 바꾼다
  sns_topic_arns = []   # 예) arn:aws:sns:us-east-1:{AWS_ACCOUNT_ID}:{TOPIC}
  alarm_names    = []
}

# DR 점검 페이지. 적지 않으면 azure/dr-switch 의 output maintenance_url 을 자동으로 읽는다(dr-switch 를 먼저 apply)
# dr_appgw_error_page_url = "" # 점검 페이지 없이 만들 때만
