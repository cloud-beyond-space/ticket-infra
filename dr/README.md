# DR (AWS 서울 리전 장애 → Azure 전환과 복귀)

인프라를 처음 세팅하거나 다시 만들었을 때 이 순서대로 한다. 각 단계가 끝났는지는 `./dr/bootstrap.sh` 가 보여 준다.

## 처음 세팅 순서

| 순서 | 할 일 | 방법 |
|---|---|---|
| 0 | 도구 · 접속 준비 | aws · az · kubectl · terraform · python3, bash 4.4 이상(`brew install bash`). kubectl 컨텍스트 `dr-aws`(EKS), `dr-azure`(AKS) |
| 1 | 팀 인프라 | 팀 순서대로 aws/*, azure/core apply, 앱 배포, Site-to-Site VPN 연결 |
| 2 | 스위치 · 점검 페이지(Blob) | `cd azure/dr-switch && terraform apply` |
| 3 | Route 53 헬스 체크 · 점검 페이지(CloudFront) | `aws/50-edge/terraform.tfvars` 에 `dr_switch`, `dr_maintenance = {}`, `dr_origin_health_path`, `dr_azure_health_check` (예시는 terraform.tfvars.example) → apply |
| 4 | App Gateway 502 오류 페이지 | `azure/core/env.dev.tfvars` 에 `dr_appgw_error_page_url`(2의 maintenance_url) → `terraform apply -target=module.edge` (공유 스택, 팀과 시간 맞춤) |
| 5 | RDS → Azure 3306 아웃바운드(복귀용) | `aws/15-vpn/terraform.tfvars` 에 `azure_vpn_gateway_ip` → `terraform apply -target=aws_vpc_security_group_egress_rule.db_to_azure_mysql` |
| 6 | 설정 파일 | `dr/check/dr-check.env`, `dr/verify/dr-verify.env` (예시에서 복사, git 제외). 헬스 체크 ID는 3의 output |
| 7 | 정방향 복제 RDS → Azure | 팀 스크립트 `azure/core/modules/data/scripts/mysql-replication-start.sh` (mysql-toolbox 필요) |
| 8 | 나머지 채우기 | `./dr/bootstrap.sh apply`: Key Vault 운영자 IP, Azure read_only ON, 진단 DaemonSet, heartbeat 기록기, 실행 권한 |
| 8-1 | 평소 백업 RDS → Blob | `cd azure/dr-backup && terraform apply` → `./dr/backup/backup.sh setup` → `./dr/backup/backup.sh run` |
| 9 | 확인 | `./dr/bootstrap.sh` 결론 "준비됨" → `./dr/check/dr-status.sh --precheck` "훈련 시작 가능" |
| 10 | 예매 스모크 | `export SMOKE_PASSWORD=...` 후 `./dr/verify/smoke.sh https://aws-origin.<도메인>` |

- 비밀번호 · 키는 코드 · git · tfvars 예시에 두지 않는다. Secrets Manager · Key Vault · 환경 변수만 쓴다
- `*.tfvars`, `dr-check.env`, `dr-verify.env`, 로그 폴더는 git 에 올리지 않는다
- `dr-verify.env` 의 `SKIP_CHECKS` 에 이 환경에 없는 구성의 점검 번호를 적는다(dev 예시는 example 파일). 그 항목의 FAIL은 SKIP으로 표시되고 판정에서 빠진다. prod 에서는 비운다
- 실제 리전 전체 장애에서는 failover 2단계(EKS 앱 0, ALB 점검 규칙)가 AWS API를 못 불러 실패한다. 이 단계는 최선 노력이라 경고만 남기고 전환을 계속한다. 사용자 차단(스위치, Route 53)과 Azure 승격은 서울 리전과 무관하다. 이때 복귀 전에 failback.sh 가 AWS 쪽 쓰기 확인을 한 번 더 묻는다
- Key Vault 운영자 IP와 Azure read_only 는 Terraform 밖 설정이라 azure/core 전체 apply 때 되돌아갈 수 있다. 그때 `bootstrap.sh apply` 를 다시 돌린다

## 폴더

| 폴더 · 파일 | 하는 일 |
|---|---|
| `bootstrap.sh` | DR 구성 점검 · 빠진 것 채우기 |
| `switch.sh` | 스위치 ALLOW / DENY (Route 53 이 AWS로 보낼지) |
| `inject.sh` | 장애 주입 · 해제 (NACL) |
| `failover.sh` | 전환: 선언 → EKS 0 → 스위치 DENY → 복제 중지 → Azure 승격 → 점검 → Route 53 (웜) |
| `failback.sh` | 복귀: 역방향 복제 → Azure 점검 → RDS 승격 → EKS 복구 → 스위치 ALLOW → 정방향 재연결 |
| `check/` | 판단 스크립트 `dr-status.sh` (0~6 전환 판단, `--failback` 7~11 복귀 판단, `--precheck`) |
| `verify/` | 전환 · 복귀 점검 `verify-failover.sh`, `verify-failback.sh`, 예매 스모크 `smoke.sh` |
| `rds/` | RDS 도구 Pod `rds-toolbox.sh`, 복귀의 RDS 쪽 `failback-rds.sh` |
| `diag/` | 진단 DaemonSet (AZ별 VPC DNS · RDS · backend 확인) |
| `probe/` | heartbeat 기록기 dr-probe (RPO 측정) `probe.sh` |
| `traffic/` | 트래픽 발생기 `traffic.py` (사용자 장애 시간, 응답 사이트, 예매 기록) |
| `maintenance/` | 점검 페이지 HTML (CloudFront S3 · Azure Blob 공용), ALB 점검 규칙 `alb.sh` |
| `backup/` | 평소 백업 CronJob (RDS 덤프 → Azure Blob 15분마다) `backup.sh` |

변경 기록은 저장소 루트의 `DR-CHANGES.md`.
