variable "enabled" {
  description = "IAM OIDC 공급자 · 역할 · EKS access entry 를 만든다. 기본 false 라 값만 채워 apply 해도 아무것도 생기지 않는다(AWS 담당이 검토 뒤 true)"
  type        = bool
  default     = false
}

variable "azure_tenant_id" {
  description = "Entra ID 테넌트 ID. azure/dr-control-plane 의 terraform output identity.tenant_id"
  type        = string
  default     = ""
}

variable "identity_principal_id" {
  description = "DR 실행 VM 관리 ID 의 object ID(principal_id). azure/dr-control-plane 의 terraform output identity.principal_id. 신뢰 조건 sub 에 들어가 이 ID 만 역할을 맡을 수 있다"
  type        = string
  default     = ""
}

variable "identity_client_id" {
  description = "DR 실행 VM 관리 ID 의 client ID. azure/dr-control-plane 의 terraform output identity.client_id. v2.0 토큰의 azp 값이라 AWS 가 대상으로 비교한다"
  type        = string
  default     = ""
}

variable "audience" {
  description = "관리 ID 토큰의 aud. VM 은 api://AzureADTokenExchange 로 요청하지만, v2.0 토큰의 aud 에는 그 앱의 고정 ID 가 들어온다(모든 테넌트가 같은 공개 값)"
  type        = string
  default     = "fb60f99c-7a34-4190-8149-302f77469936"
}

variable "permissions_boundary_arn" {
  description = "역할 권한 상한. 팀 규칙은 team-terraform-apply. 그 정책이 us-east-1 호출을 막으면 Route 53 · CloudWatch(us-east-1) 조회가 막힌다 → README '권한 경계' 확인"
  type        = string
  default     = null # 비우면 이 계정의 team-terraform-apply (locals.tf). 공개 저장소라 계정 번호를 적어 두지 않는다
}

variable "allow_fault_injection" {
  description = "장애 주입 · 해제(inject.sh)용 NACL 규칙(public · db 서브넷에 연결된 NACL) 추가 · 삭제 권한. 훈련 때만 true. 실제 DR 에는 필요 없다"
  type        = bool
  default     = false
}

variable "dr_secret_prefix" {
  description = "DR 계정 비밀(dr_probe, dr_dump 등) 이름 앞부분. probe.sh · backup.sh 기본값 ticketing/dr/"
  type        = string
  default     = "ticketing/dr/"
}

variable "monitor_enabled" {
  description = "dr-monitor AKS 판(B안) 의 IAM OIDC 공급자(AKS 발급자) · 역할을 만든다. 기본 false"
  type        = bool
  default     = false
}

variable "aks_oidc_issuer_url" {
  description = "AKS OIDC 발급자 주소. az aks show -g <rg> -n <aks> --query oidcIssuerProfile.issuerUrl -o tsv (끝의 / 포함 그대로)"
  type        = string
  default     = ""
}

variable "dr_alarm_prefix" {
  description = "DR 복제 경보(us-east-1) 이름 앞부분. 모니터링 팀이 이 이름으로 만들고, DR 실행 VM 이 전환 · 복귀 때 알림을 끄고 켠다(dr/monitor/alarms.sh)"
  type        = string
  default     = "overtheuniverse-ticketservice-alarm-dr-"
}

