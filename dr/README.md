# DR (AWS 서울 리전 장애 → Azure 전환과 복귀)

인프라를 처음 세팅하거나 다시 만들었을 때 이 순서대로 한다. 각 단계가 끝났는지는 `./dr/bootstrap.sh` 가 보여 준다.

## 처음 세팅 순서

| 순서 | 할 일 | 방법 |
|---|---|---|
| 0 | 도구 · 접속 준비 | aws · az · kubectl · terraform · python3, bash 4.4 이상(`brew install bash`). kubectl 컨텍스트 `dr-aws`(EKS), `dr-azure`(AKS) |
| 1 | 팀 인프라 | 팀 순서대로 aws/*, azure/core apply, 앱 배포. 게이트웨이는 양쪽 워크플로가 만들고, Site-to-Site VPN 연결은 사람이 양쪽에 직접 만든다(Terraform · 워크플로 밖) |
| 2 | 스위치 · 점검 페이지(Blob) | `cd azure/dr-switch && terraform apply` |
| 3 | Route 53 헬스 체크 · 점검 페이지(CloudFront) | `aws/50-edge/terraform.tfvars` 에 `dr_switch`, `dr_maintenance = {}`, `dr_origin_health_path`, `dr_azure_health_check` (예시는 terraform.tfvars.example) → apply |
| 4 | App Gateway 502 오류 페이지 | 2를 먼저 apply하면 `azure/core` 가 `maintenance_url` 을 자동으로 읽는다. 이미 있는 게이트웨이에는 `terraform apply -target=module.edge` (공유 스택, 팀과 시간 맞춤) |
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

## 파일럿 라이트

평소 Azure 에는 MySQL(복제 중) · VPN · App Gateway 공인 IP(20.41.107.87) · 스위치 · 백업 스토리지만 둔다. AKS 와 App Gateway 는 지워 두고, 전환할 때 Terraform 으로 다시 만든다.

| 할 일 | 방법 |
|---|---|
| 준비 | `dr/check/dr-check.env` 의 `STRATEGY=pilot`. `azure/core/terraform.tfvars` 에 팀장이 준 관리자 object ID (git 밖). VPN 터널 IP · PSK 는 넣지 않는다(azure/core 가 받지 않는다). 앱 대기 overlay 는 `dr/pilot/aks-standby`(웹 2 · WAS 0, 다른 걸 쓰면 `PILOT_APP_OVERLAY`). kubelogin, terraform 1.17+ |
| 지우기 전 확인 | AKS 가 있는 상태에서 `./dr/pilot/pilot.sh plan` → "허용 밖 변경 0건". 허용 밖 변경이 있으면 값이 팀 state 와 다르다는 뜻이라 지우지 않는다 |
| 평소 상태로 | `./dr/pilot/pilot.sh down`: ticketing 네임스페이스 → bootstrap-argocd destroy → AKS → App Gateway 순서 (Azure read_only ON, Azure backend 1 이하일 때만. 팀과 시간 맞춤) |
| 평소 점검 | `./dr/rds/rds-toolbox.sh up` → `./dr/bootstrap.sh` · `dr-status.sh --precheck` (Azure MySQL 은 EKS rds-toolbox → VPN 경로로 본다) |
| 전환 | `failover.sh` 4단계가 `pilot.sh up`: plan 검사 → apply → kubeconfig → Argo CD → 앱 동기화 → mysql-toolbox. 이 시간이 RTO 에 들어간다 |
| 복귀 | `failback.sh` 가 정방향 복제를 다시 붙인 뒤 10단계에서 `pilot.sh down` |

- plan 검사: 변경이 AKS · 노드 풀 · AKS 관련 역할 할당 · 모니터 연결(module.platform), App Gateway, backend federated credential 밖에 하나라도 있으면 apply 하지 않는다. VPN · MySQL · Key Vault · 네트워크가 바뀌면 복제가 끊기기 때문이다
- VPN 연결(로컬 네트워크 게이트웨이 2개 · 연결 2개)은 사람이 직접 만들고 Terraform state 에 없다. `azure/core` 는 VPN Gateway 만 만들고 VPN 터널 IP · PSK 변수가 없다. 그래서 `azure/core` 의 plan · apply 는 VPN 연결을 바꾸거나 지울 수 없다
- `pilot.sh` · `failover.sh` · `backup-strategy.sh` 는 PSK 가 필요 없다. 팀장 묶음의 `psk-env.sh` · `psk-to-keyvault.sh` 는 쓰지 않는다
- VPN 연결을 다시 만들 때는 사람이 AWS 터널 IP · PSK 를 넘겨받아 Azure 에 직접 넣는다(파일 · git · GitHub 에 남기지 않는다). `azure/core` 를 지울 때는 Azure 의 연결 2개와 로컬 네트워크 게이트웨이 2개를 사람이 먼저 지운다
- Key Vault 허용 IP 는 `-var data_key_vault_allowed_ips` 로 목록 전체(현재 + 이 PC)를 넘긴다. 안 넘기면 빈 목록이 적용돼 허용 IP 가 전부 지워진다
- core apply 첫 시도가 Data Collection Rule 400 으로 실패할 수 있어 pilot.sh 가 plan 검사부터 한 번 더 한다
- 앱 저장소(cloud-beyond-space/Ticket)에 AKS overlay 가 없어 Argo CD 만으로는 앱이 안 뜬다. 웜 대기 상태의 AKS 에서 뜬 구성을 `dr/pilot/aks-standby` 로 정리해 두고 `kubectl apply -k` 로 넣는다(뜨는 법: `dr/pilot/snapshot-aks.sh`). 비밀값은 없고 이미지 태그는 고정이라 앱 버전이 바뀌면 같이 바꾼다
- 팀 Functions 의 AKS 주소 설정(integration)은 재생성 뒤 옛 값으로 남는다. 우리 DR 스크립트는 쓰지 않는다

## 단계별로 쓰는 스크립트

폴더는 하는 일(기능)로 나눠 두었고, 아래 표는 DR 흐름 순서로 본 지도다. 명령은 모두 저장소 루트(ticket-infra)에서 실행한다.

| 단계 | 언제 | 스크립트 · 명령 | 하는 일 |
|---|---|---|---|
| 1. 처음 세팅 | 인프라를 새로 만들었을 때 한 번 | `bootstrap.sh [apply]` | DR 구성 점검 · 빠진 것 채우기 (위 "처음 세팅 순서") |
| | | `backup/backup.sh setup` | 평소 백업 CronJob 설치 |
| | | `probe/probe.sh setup` | heartbeat 기록기 설치. 워크플로 `dr/control-plane deploy` 가 없을 때 자동으로 한다. 손으로 할 때만 쓴다 |
| | | `monitor/monitor.sh setup` | 감시 작업 설치(복제 · heartbeat 지표를 CloudWatch 로). `aws/30-compute` apply 뒤. AKS 판은 워크플로가 없을 때 자동으로 설치한다 |
| | | `diag/dr-diag.yaml` | 진단 DaemonSet (워크플로 또는 bootstrap 이 적용) |
| 2. 평소 · 훈련 전 | 회차 시작 전마다 | `bootstrap.sh`, `check/dr-status.sh --precheck` | "훈련 시작 가능 [전략]" 확인 |
| | 파일럿 평소 상태 만들기 | `pilot/pilot.sh plan` → `pilot/pilot.sh down` | AKS · App Gateway 삭제 (재생성 가능 확인 뒤) |
| | 측정 도구 켜기 | `traffic/traffic.py run`, `check/dr-status.sh` 1분 루프 | 사용자 장애 시간 · 판단 기록 |
| 3. 장애 | 훈련에서만 | `inject.sh apply` (T0) | NACL 로 ALB · DB 차단 |
| 4. 판단 · 선언 | 장애 뒤 | `check/dr-status.sh` (0~6번) | 진짜 리전 장애인지 판단, 사람이 선언 (T1) |
| 5. 전환 | 선언 뒤 | `failover.sh` (T2~T6) | 펜싱 → 스위치 DENY → [pilot: `pilot.sh up`] → 복제 중지 → 승격 → WAS 증설 → 1차 점검 → Route 53 → 2차 스모크 |
| | 안에서 불리는 것 | `switch.sh`, `maintenance/alb.sh`, `verify/verify-failover.sh`, `verify/smoke.sh`, `phase.sh` | |
| | 전환 뒤 | `probe/probe.sh rpo <T0>` | RPO |
| 6. 복귀 판단 | AWS 복구 뒤 | `inject.sh release`, `check/dr-status.sh --failback` (7~11번) | 복귀해도 되는지 |
| 7. 복귀 | 승인 뒤 | `rds/rds-toolbox.sh up` → `failback.sh` (T7a~T7b) | 역방향 복제 → Azure 점검 → RDS 승격 → EKS 복구 → 스위치 ALLOW → 정방향 재연결 → [pilot: `pilot.sh down`] |
| | 안에서 불리는 것 | `rds/failback-rds.sh`, `verify/verify-failback.sh`, `maintenance/alb.sh`, `switch.sh` | |
| 8. 기록 | 회차 끝 | `traffic/traffic.py summary`, `dr-logs/*.log`, `verify/verify-logs/` | 측정값의 근거 (공식 값은 로그) |

- 전략별로 다른 부분만 `STRATEGY`(dr-check.env · dr-verify.env 두 곳)로 갈린다. warm 은 AKS 를 둔 채, pilot 은 `pilot/` 가 AKS · App Gateway 를 지우고 다시 만든다. backup 은 `backup-strategy/` 가 MySQL 까지 지우고, 전환 때 다시 만들어 덤프를 복원한다(복귀는 느린 길)
- 로그 폴더(`dr-logs/`, `check/dr-logs/`, `verify/verify-logs/`, `traffic/logs/`)와 `*.env` 는 git 에 올리지 않는다

## 폴더

| 폴더 · 파일 | 하는 일 |
|---|---|
| `bootstrap.sh` | DR 구성 점검 · 빠진 것 채우기 |
| `switch.sh` | 스위치 ALLOW / DENY (Route 53 이 AWS로 보낼지) |
| `inject.sh` | 장애 주입 · 해제 (NACL). ALB 규칙은 public, DB 규칙은 db 서브넷에 연결된 NACL 에 넣는다 |
| `nacl-lib.sh` | 서브넷에 연결된 NACL 찾기 (`inject.sh` · `run-t2.sh` · `verify/` 가 쓴다) |
| `failover.sh` | 전환: 선언 → EKS 0 → 스위치 DENY → (파일럿: AKS 재생성) → 복제 중지 → Azure 승격 → 점검 → Route 53 |
| `failback.sh` | 복귀: 역방향 복제 → Azure 점검 → RDS 승격 → EKS 복구 → 스위치 ALLOW → 정방향 재연결 → (파일럿: AKS 삭제) |
| `phase.sh` | DR 단계(T0, T2~T6)를 CloudWatch DR/Test 에 올림 (dr-watch 회차 기록용) |
| `approval-lib.sh` | 사람 승인을 터미널(yes)이나 dr-watch 화면에서 받는 `confirm` 함수. `failover.sh` · `failback.sh` 가 불러 쓴다. 질문에 닿으면 `dr-logs/approval/pending.env` 를 쓰고, 화면에서 승인하면 생기는 `approved-<ID>` 나 터미널 입력 중 먼저 온 쪽으로 진행한다. 시간이 지나도 스스로 진행하지 않고, 중단은 터미널에서만 한다 |
| `check/` | 판단 스크립트 `dr-status.sh` (0~6 전환 판단, `--failback` 7~11 복귀 판단, `--precheck`) |
| `verify/` | 전환 · 복귀 점검 `verify-failover.sh`, `verify-failback.sh`, 예매 스모크 `smoke.sh` |
| `rds/` | RDS 도구 Pod `rds-toolbox.sh`, 복귀의 RDS 쪽 `failback-rds.sh` |
| `diag/` | 진단 DaemonSet (AZ별 VPC DNS · RDS · backend 확인) |
| `probe/` | heartbeat 기록기 dr-probe (RPO 측정) `probe.sh` |
| `monitor/` | 감시 작업 dr-monitor (사전 점검이 읽는 지표를 올린다) `monitor.sh` |
| `traffic/` | 트래픽 발생기 `traffic.py` (사용자 장애 시간, 응답 사이트, 예매 기록) |
| `maintenance/` | 점검 페이지 HTML (CloudFront S3 · Azure Blob 공용), ALB 점검 규칙 `alb.sh` |
| `pilot/` | 파일럿 라이트 `pilot.sh` (status · plan · up · down), AKS 대기 overlay `aks-standby/`, 뜨는 스크립트 `snapshot-aks.sh` |
| `backup/` | 평소 백업 CronJob (RDS 덤프 → Azure Blob 15분마다) `backup.sh` |
| `watch/` | dr-watch(DR Control Plane) 화면. 이 폴더의 스크립트를 그대로 불러 판단 결과를 보여 주고, 전환 · 복귀 · 승인을 화면에서 한다. 스크립트 위치는 적지 않아도 찾는다. 사용법은 `watch/README.md` |
| `backup-strategy/` | 백업 전략 `backup-strategy.sh` (status · down · up · fetch · restore · 복귀 느린 길). 사용법은 `backup-strategy/README.md` |

변경 기록은 저장소 루트의 `DR-CHANGES.md`.
