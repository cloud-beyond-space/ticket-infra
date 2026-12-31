# DR 팀 변경 기록

DR 팀이 이 저장소에 추가한 것만 적는다. 기존 동작을 빼거나 바꾸지 않는 것을 원칙으로 하고, 새 기능은 변수를 넣었을 때만 켜진다.
작성: DR 팀(정진영). 브랜치: `dr/jjy` 에서 작업 → PR

## 2026-12-18 Route 53 전환 통제 (Azure 상태 확인 · 스위치)

### 왜

지금 구성은 보조 레코드(Azure App Gateway)에 상태 확인이 없어, Route 53이 Azure를 늘 정상으로 본다.

- AWS 원본이 실패하면 약 90초 만에 준비되지 않은 Azure로 사용자를 보낸다. DB 승격 전이면 사용자가 복제본에 쓰게 될 수 있다
- AWS가 다시 살아나면 사람이 확인하기 전에 자동으로 AWS로 돌아간다. Azure에서 쓰인 데이터가 있으면 이중 쓰기가 된다

DR 시나리오(서울 리전 장애 → Azure 전환 → 사람이 확인한 뒤 AWS 복귀)에 맞게 전환 시점을 통제하는 장치를 추가한다.

### 추가한 것

| 위치 | 파일 | 내용 |
| --- | --- | --- |
| `aws/50-edge` | `main-dr-gate.tf` (새 파일) | Azure 상태 확인(App Gateway IP, Host · SNI = 서비스 주소), 스위치 상태 확인(HTTPS_STR_MATCH, ALLOW), 계산형 상태 확인(원본 그리고 스위치) |
| `aws/50-edge` | `variables.tf` (끝에 추가) | `dr_azure_health_check`, `dr_switch`. 기본값 null = 아무것도 만들지 않음 |
| `aws/50-edge` | `outputs.tf` (끝에 추가) | `dr_health_check` (azure · switch · aws_gate · primary 의 ID) |
| `aws/50-edge` | `terraform.tfvars.example` (끝에 추가) | 두 변수 예시(주석) |
| `aws/50-edge` | `main-failover.tf` (두 줄) | 주 레코드 `health_check_id` → `local.dr_primary_health_check_id`, 보조 레코드에 `health_check_id = local.dr_secondary_health_check_id`. 변수가 없으면 기존 값(origin / 없음)과 같다 |
| `azure/dr-switch` | 새 폴더 (새 state `dr/switch/dev/terraform.tfstate`) | 리소스 그룹 `…-rg-dr`, 스토리지 계정(공개 정적 웹사이트, 공유 키 끔), `aws-allowed.txt`(처음 ALLOW, 이후 내용은 Terraform이 덮어쓰지 않음), apply 한 사람에게 Blob 쓰기 역할 |

바꾸지 않은 것: 리전 장애 알람(`main-alarm.tf`)은 계속 AWS 원본 상태 확인을 본다. 감지 시각 기준은 그대로다.

### 켜는 순서

1. `azure/dr-switch` apply → `terraform output web_host`
2. `curl https://<web_host>/aws-allowed.txt` 가 `ALLOW` 인지 확인
3. `aws/50-edge/terraform.tfvars` 에 추가하고 plan → apply
   ```hcl
   dr_switch             = { host = "<web_host>" }
   dr_azure_health_check = { path = "<승격 뒤에만 200을 주는 경로>" }
   ```
4. plan에서 보여야 하는 변경: 상태 확인 3개 생성, 주 · 보조 레코드의 health_check_id 변경(교체 아님). 그 밖의 변경이 있으면 apply 하지 않는다
5. 확인: `aws route53 get-health-check-status` 로 세 상태 확인 결과, `dig ticket.<도메인>` 이 CloudFront를 가리키는지

### 켠 뒤 달라지는 동작

| 상황 | 전 | 후 |
| --- | --- | --- |
| AWS 원본 실패, Azure 준비 전 | 약 90초 뒤 Azure(준비 안 됨)로 | 주 · 보조 모두 비정상 → 주(CloudFront)로. 사용자는 CloudFront 점검 페이지 |
| Azure 앱이 승격 뒤 정상 | — | 그때 Azure로 넘어감 (T5를 사람이 통제) |
| DR 중 AWS가 살아남 | 바로 AWS로 돌아감 | 스위치가 DENY면 Azure 유지 |
| 복귀 | — | 준비가 끝난 뒤 스위치 ALLOW → 1~2분 뒤 AWS로 |
| 평소 | AWS | AWS (스위치 ALLOW, Azure는 비정상이어도 상관없음) |

### 팀 확인이 필요한 것

- `dr_azure_health_check.path`: Azure 앱이 DB 승격 뒤에만 200을 주는 경로여야 한다. 프런트 `/healthz` 처럼 DB와 무관하게 200을 주면, 웜 전략에서 승격 전에 넘어갈 수 있다. 승격 전에는 Azure backend를 0으로 두는 것과 같이 맞춘다
- 스위치 파일을 못 읽으면 DENY와 같이 취급되어 AWS로 돌아오지 못한다. 바꾼 뒤 반드시 curl로 확인한다
- 상태 확인 3개가 늘어 Route 53 요금이 조금 늘어난다(상태 확인당 월 과금, HTTPS · 문자열 검사는 추가 요금)
- 자동 장애 전환 함수(`azure/core` 의 `integration_failover`)가 켜질 경우 이 흐름과 맞는지 담당자와 확인한다

### 검증

- `aws/50-edge`: 변수 없이 plan → 인프라 변경 0건, 출력 `dr_health_check` 만 추가(primary = 기존 origin 상태 확인 ID). 기존 동작을 바꾸지 않음을 확인 (2026-12-18)
- `aws/50-edge/terraform.tfvars` 를 실제 값으로 만들었다(domain, azure_appgw_ip, azure_acme_challenge. alert_email 구독 없음). 저장소에는 올리지 않는다
- `azure/dr-switch`: validate 통과, plan 생성 6 · 변경 0 · 삭제 0 (2026-12-18)

### 적용 기록

| 시각 (KST) | 대상 | 결과 |
| --- | --- | --- |
| 2026-12-18 22:37 | `azure/dr-switch` apply | 생성 6. 스토리지 계정 `stotudrswdevov08`, 스위치 `https://stotudrswdevov08.z12.web.core.windows.net/aws-allowed.txt` = ALLOW. 첫 apply는 역할 전파 전이라 Blob 403 → 다시 apply로 해결 |
| 2026-12-18 22:39 | `aws/50-edge` apply (`dr_switch` 켬) | 생성 2 · 변경 1. switch `f9a28960-7110-5102-09fb-8cca1f73e4f7`, aws_gate `f9a28960-7585-5102-0626-1fe14278782e`. 주 레코드 health_check_id: origin `51a2880e…` → aws_gate. Azure 상태 확인(`dr_azure_health_check`)은 경로가 정해질 때까지 꺼 둠 |
| 2026-12-18 22:40 | 확인 | 스위치 상태 확인 16/16 검사 지점 Success(200), 계산형 aws_gate HealthCheckStatus 1.0 (정상) |

### 스위치 변경 스크립트 (2026-12-18 추가)

| 위치 | 내용 |
| --- | --- |
| `dr/switch.sh` (새 파일) | `status` / `allow` / `deny`. 업로드 → 인터넷에서 curl 확인 → Route 53 스위치 상태 확인 반영 대기(최대 300초) → 시각 기록. 값은 terraform output 에서 읽고, 환경 변수로 덮어쓸 수 있다 |
| `dr/.gitignore` (새 파일) | 실행 기록 `dr/dr-logs/` 를 올리지 않는다 |

- `status` 는 아무것도 바꾸지 않는다. `deny` 는 실제 서비스 경로를 바꾸므로 팀과 시간을 맞춰 실행한다
- 확인: `bash -n` 문법 검사만 했다

### 장애 주입 · 해제 스크립트 (2026-12-18 추가)

| 위치 | 내용 |
| --- | --- |
| `dr/inject.sh` (새 파일) | `status` / `apply` / `release`. 기본 NACL에 인바운드 규칙 7개(80~83 내부 · Azure 허용, 90~91 인터넷 80 · 443 거부, 92 앱 대역 → 3306 거부)를 넣고 뺀다. T0 시각을 `dr/dr-logs/inject.log` 에 남긴다 |

- 기본 NACL 하나를 서브넷 8개가 같이 써서, 내부 통신(VPC 엔드포인트, 노드 → EKS API, Azure → AWS VPN)을 먼저 허용하고 외부만 막는다
- RDS → Azure 복제(172.16.20.0/28 → 3306)는 막지 않는다. 시나리오대로 남은 복제분이 Azure로 넘어간다
- 같은 번호에 다른 규칙이 있으면 주입하지 않고, 해제할 때도 이 스크립트가 넣은 것과 같은 규칙만 지운다
- `apply` 는 팀 환경 서비스를 실제로 끊는다. 팀과 시간을 맞춰 실행한다
- 확인: `bash -n` 문법 검사만 했다

### DR 판단 스크립트 (2026-12-18 추가)

| 위치 | 내용 |
| --- | --- |
| `dr/check/` (새 폴더) | 판단 절차 0~6번 스크립트(`dr-status.sh` 묶음). 노션 "DR 판단 절차 스크립트 코드"와 같은 코드에 현재 인프라를 반영 |
| `dr/check/dr-check.env.example` | 설정 예시. 실제 값은 `dr-check.env`(올리지 않음) |

현재 인프라에 맞춰 바꾼 것
- Azure 입구 확인: Front Door 기본 주소 → App Gateway IP에 서비스 이름으로 접속(`AZURE_RESOLVE`, curl --resolve). 선언 전에는 Azure 앱이 0이라 502도 "입구 살아 있음"으로 본다
- Azure 상태 확인 ID(`R53_HC_AZURE`)가 비어 있으면 사전 점검에서 SKIP
- AWS 판단은 원본 상태 확인(`R53_HC_AWS` = aws-origin)을 본다. 계산형은 상태 조회 API가 되지 않는다

### 정방향 복제 기록 (2026-12-18)

| 단계 | 결과 |
| --- | --- |
| 0. Azure 앱 | backend 0/0, frontend 2/2 (Azure DB에 쓰지 않음) |
| 1. RDS 준비 (`init-replication.sh`) | 복제 계정 repl_azure(SSL 필수), binlog 72시간, 8.4.13, GTID ON, ROW |
| 2. 덤프 (`--dump`) | GTID_BEFORE = GTID_AFTER = `c34a2b4b-fabd-11f1-a00e-0affea3ee421:1-209`, 2.3MB, DEFINER 0 |
| 3. Azure 복원 (mysql-toolbox 경유) | RESTORE_OK, 테이블 15개(세션 테이블은 소문자 `spring_session` 으로 생성), 파드의 덤프 파일 삭제 |
| 4. RDS 보안 그룹 | 3306 에 `172.16.20.0/28`(Azure MySQL 서브넷) 허용 이미 있음, 변경 없음 |
| 5. CA 인증서 | `ap-northeast-2-bundle.pem` (서울 리전 번들, 레포 밖 ~/dr-work) |
| 6. 복제 시작 (`mysql-replication-start.sh`, 23:33) | GTID reset `1-209` 후 VPN 경유 연결, Auto_Position 1, SSL Yes |
| 7. 상태 | IO Yes, SQL Yes, Seconds_Behind_Source 0, Retrieved `210-212`, Executed `1-212`, 오류 없음 |

복제는 이때부터 계속 켜 둔다. 끄기: `mysql-replication-stop.sh`. kubectl 컨텍스트는 `dr-azure` 여야 한다(AWS 작업 때는 `dr-aws`).
GTID reset 으로 Azure MySQL 의 기존 자동 백업은 복원에 쓸 수 없게 됐다(팀 공유 필요).

확인된 문제: `lower_case_table_names` 가 RDS 0, Azure 1 로 다르다(Azure는 만든 뒤 못 바꾼다)
- 대문자 테이블은 `SPRING_SESSION`, `SPRING_SESSION_ATTRIBUTES` (로그인 세션) 두 개다
- 정방향(RDS → Azure)은 Azure가 이름을 소문자로 바꿔 받으므로 동작한다
- 역방향(Azure → RDS, 복귀)은 Azure가 소문자 이름으로 보내 RDS(대소문자 구분)에서 테이블을 찾지 못해 멈출 수 있다
- 역방향 테스트 전에 정한다: (1) 역방향 복제에서 세션 테이블 제외(RDS 복제 필터, 세션은 다시 로그인) 또는 (2) 앱이 소문자 테이블 이름을 쓰게 변경(앱 팀)

### 사전 점검 보강 (2026-12-18 23:38)

감시 작업(CloudWatch 지표)이 아직 없어 복제 · 감시 작업 항목이 FAIL 이었다. 지표가 없을 때 직접 조회하도록 고쳤다.
- `dr/check/dr-lib.sh`: `azure_replica_direct` 추가. AKS `mysql-toolbox` 파드에서 `SHOW REPLICA STATUS` 를 읽는다(관리자 비밀번호는 파드에 마운트된 파일에서 읽어 PC를 거치지 않음)
- `dr/check/dr-precheck.sh`: 복제 지표가 없으면 직접 조회. 직접 조회 성공 시 감시 작업은 FAIL 대신 WARN
- `dr/check/dr-check.env.example`: `AZURE_MYSQL_HOST`, `TOOLBOX_NS`, `TOOLBOX_POD`, `AZURE_MYSQL_ADMIN` 추가

결과: Route 53 AWS · 복제(지연 0초, 직접 조회) · VPN(2) · AKS(2) · 스위치 OK, heartbeat · 감시 작업 WARN(미배포), Route 53 Azure SKIP → 결론 "훈련 시작 가능 [warm]"

### 전환·복귀 점검 스크립트 `dr/verify/` (2026-12-18 23:50)

팀원이 만든 dr-verify(Front Door 기준)를 현재 인프라에 맞게 고쳐 가져왔다. 읽기와 테스트 예매만 하고 스위치 · DB · DNS는 바꾸지 않는다.
- Front Door 항목 제거(C3 오리진, E2 사용자 지정 도메인). 1차 스모크와 인증서는 App Gateway IP에 서비스 도메인을 붙여 확인(`AZURE_RESOLVE`)
- AWS 계산형 헬스 체크(S3)는 CloudWatch `HealthCheckStatus` 로 조회(계산형은 상태 조회 API 미지원)
- 점검 화면 판정: Azure 경유 502(App Gateway 오류 페이지), AWS 경유 503(CloudFront) 둘 다 허용 + 점검 문구
- NACL 판정: VPC 기본 NACL, 앱 대역 `10.0.10.0/23` (`inject.sh` 와 같음)
- DB 조회: Azure는 `mysql-toolbox` 의 마운트된 비밀번호 파일, AWS는 표준 입력으로 넘김(명령 인자에 비밀번호를 두지 않음). EKS mysql 파드는 미정
- 헬스 경로 `/healthz`, 복귀 점검의 AWS 시험 경로는 `aws-origin`(ALB 원본, 사용자 경로와 분리)
- 앱 API(로그인 · 예매)가 정해지지 않아 `LOGIN_PATH` 가 비면 예매 흐름은 PENDING
- `dr-verify.env`(실제 값)와 `verify-logs/` 는 올리지 않는다

### 앱·배포 확인과 점검 스크립트 수정 (2026-12-19 새벽)

- Azure 이미지 태그 `3.0` 과 `7eb2752` 는 ACR에서 다이제스트가 같다(backend, frontend). 양쪽 앱 버전은 같다
- `dr/verify/verify-failback.sh` D6: 태그 이름이 달라도 ACR 다이제스트가 같으면 같은 버전으로 본다
- Route 53 AWS 헬스 체크(`/healthz`)는 frontend nginx 고정 응답이다. 쓰기 가능 여부를 보는 공통 경로를 앱 팀에 요청했다(노션 요청서). 반영 전까지는 운영 규칙(평소 Azure 앱 0, 승격 전 Azure backend 증가 금지, 복귀 때 RDS 쓰기 허용 전 EKS 앱 0)으로 막는다

### 점검 페이지 (2026-12-19 새벽 적용)

| 대상 | 변경 | 결과 |
| --- | --- | --- |
| `dr/maintenance/index.html` | 장애 · 페일백 공통 점검 화면 (외부 파일 없음, 30초 새로고침, 문구 "점검") | |
| `azure/dr-switch` | `$web/maintenance/index.html` Blob 추가 (1 add) | https://stotudrswdevov08.z12.web.core.windows.net/maintenance/index.html 200 |
| `aws/50-edge` | `main-dr-maintenance.tf`: us-east-1 S3 + OAC + 버킷 정책. CloudFront: 점검 원본, `/maintenance/*`, 오류 응답 502·504 → 점검 페이지(503, 캐시 10초), ALB 원본 연결 3초 · 2회 (5 add, 1 change, 0 destroy) | CloudFront Deployed, /maintenance/index.html 200 |

- 변수 `dr_maintenance` (null 이면 변경 없음), `terraform.tfvars` 에 `dr_maintenance = {}`
- 503은 오류 응답 대상에서 뺐다. 앱이 Redis 장애 때 예매 API를 정상 동작으로 503 응답한다
- App Gateway 502 오류 페이지 (2026-12-19 05:42): `azure/core` 에 게이트웨이 단위 `custom_error_configuration` 추가(변수 `dr_appgw_error_page_url`). `-target=module.edge.azurerm_application_gateway.this` 로 0 add, 1 change, 0 destroy
  - 확인: App Gateway 경유 `/api/health/writable` → 502 + 점검 화면. AGIC 동기화(Ingress 주석 변경, 90초) 뒤에도 `customErrorConfigurations` 유지
  - 리스너 단위가 아니라 게이트웨이 단위로 둔 이유: 리스너는 AGIC가 다시 만들어 리스너 설정은 지워진다

### 4단계: Route 53 헬스 체크를 DB 쓰기 가능 경로로 (2026-12-19 12:57 적용)

- 앱: `GET /api/health/writable` (Ticket 2a1267b, 팀장 작업). 쓰기 가능 200, read_only 503, DB 확인 실패 503
- `aws/50-edge`: 변수 `dr_origin_health_path` (main-failover.tf 1줄), `dr_azure_health_check = { path = "/api/health/writable" }`
- apply: 1 add (Azure 헬스 체크 01a28c71-92d9-5102-0750-0656cfbcc7e8), 2 change (원본 헬스 체크 경로, 보조 레코드에 헬스 체크 연결), 0 destroy
- 확인: AWS 원본 Success 16/16, Azure Failure 16/16 (backend 0 → 502, 평소 대기), dig → CloudFront
- 판단 · 점검 스크립트 설정(`dr-check.env`, `dr-verify.env`)의 헬스 경로와 Azure 헬스 체크 ID를 맞췄다
- Azure MySQL `read_only` 평소 ON (2026-12-19 13:00, `az mysql flexible-server parameter set`, 재시작 없음). Terraform이 관리하지 않는 값이다
  - 확인: 복제 IO · SQL Yes, 지연 0, Executed 1-377 (계속 적용됨). 직접 쓰기(앱 · 수동)만 막힌다
  - 덤프 복원 등 Azure에 직접 쓸 때는 잠깐 OFF 했다가 다시 ON
- 남은 것: 승격 절차에 복제 중지 → read_only OFF → backend 증설 순서 (5단계), 평소 Azure frontend 0 여부 Azure 담당 확인

### 5단계: RDS 도구 Pod와 복귀 RDS 쪽 스크립트 (2026-12-19 오후)

- `dr/rds/rds-toolbox.sh` (up · status · sql · down): EKS에 RDS 접속용 임시 Pod. Azure mysql-toolbox 와 같은 역할
  - 관리자 비밀번호는 RDS 관리 Secrets Manager 값 → 표준 입력 → 임시 Secret → Pod 안 ~/.my.cnf(600). init-replication.sh 와 같은 방식, 작업 뒤 down
  - terraform output 을 못 읽으면 aws rds describe-db-instances 로 주소 · 비밀 ARN을 찾는다
  - 확인: RDS 8.4.13, read_only 0, lower_case_table_names 0, gtid_mode ON
- `dr/rds/failback-rds.sh` (check · prepare · attach · status · detach · cleanup): 복귀의 RDS 쪽. Azure 쪽은 팀 스크립트 mysql-failback-*.sh
  - 빠른 길: RDS gtid_executed 가 Azure 에 모두 포함되면 덤프 없이 RDS를 Azure 복제본으로 붙인다(GTID 자동 위치, TLS)
  - 받이 통: RDS에 소문자 spring_session, spring_session_attributes (SPRING_SESSION 대소문자 문제)
  - AWS에 Azure 사설 DNS 전달 규칙이 없어 Azure MySQL 이름을 못 푼다 → 사설 IP(172.16.20.4, 사설 DNS 영역에서 읽음) 사용. RDS 쪽 → 172.16.20.4:3306 연결 OK
  - check 결과(15:50): RDS · Azure 모두 1-413, RDS에만 있는 거래 0건, Azure binlog 보관 24시간
- 나중에: AWS Route 53 Resolver 전달 규칙(mysql.database.azure.com → 172.16.3.4), 복귀 · 전환 절차의 GitHub Actions 워크플로화(승인 단계)

### 복귀 판단 7~11 (팀원 조사 반영, 2026-12-19)

- `dr/check/check-failback-ready.sh`, `dr-status.sh --failback`: 7 장애 공지(훈련: 주입 해제) · 8 원인 기능 계속 정상(서울 API, ALB, 두 AZ 진단) · 9 사용자 차단(스위치 DENY) · RDS 쓰기 차단(EKS backend 0) · 10 데이터(failback-rds.sh check) · 11 점검 시간 · 담당자(사람 질문)
- 사람 확인 항목은 질문으로 묻는다. FAILBACK_ASK=0 이면 PENDING
- 팀원 조사와 다른 점: 사용자 차단 = AWS 스위치, Azure 차단 = 앱 0 + read_only ON(헬스 경로 503), RDS read_only 대신 EKS 앱 0, 같은 RDS를 GTID로 재사용

### 역방향 복제 단독 시험 (2026-12-19 16:02 ~ 16:45)

서비스는 AWS 그대로, Azure 앱 0 그대로. Azure MySQL만 잠깐 승격해서 Azure → RDS 복제를 시험하고 원래대로 되돌렸다.

| 단계 | 결과 |
| --- | --- |
| 정방향 중지, Azure 승격 | Azure gtid c34a:1-416 |
| Azure 복제 계정 (mysql-failback-prepare.sh) | Key Vault 방화벽에 PC IP가 없어 실패 → 임시 허용(끝나고 삭제). read_only ON이면 CREATE USER 불가 → OFF 후 생성 |
| RDS → Azure 연결 (failback-rds.sh attach) | Replica_IO = Connecting. RDS 보안 그룹에 아웃바운드 규칙이 없음 → aws/15-vpn/main-dr-failback.tf 추가(sgr-00a8fdbdf93050d66) 후 IO · SQL Yes, TLS |
| Azure 시험 쓰기 → RDS | 시험 테이블 1행, 소문자 spring_session 1행이 RDS 받이 통으로 도착, 대문자 SPRING_SESSION 0행. 복제 계속 동작 |
| 시험 데이터 삭제, detach | Azure에서 지운 것이 RDS에 반영, RDS 복제 해제 |
| 정방향 재연결 (SKIP_GTID_RESET=1) | **RDS의 받이 통 DDL(c34a:418, 419 CREATE / 423, 424 DROP)이 Azure로 넘어감** → CREATE에서 1066으로 멈춤. DROP이 적용됐다면 Azure 진짜 세션 테이블이 지워졌다 |
| 복구 | Azure에서 4개 GTID 건너뛰기 → 받아 둔 relay log에서 다시 실행해 실패 → 원본 설정 삭제(relay log 삭제) 후 다시 연결 → 4개를 빼고 받음 |
| 마무리 | 정방향 IO · SQL Yes, 지연 0, RDS · Azure 모두 c34a:1-427, Azure 세션 테이블 유지, Azure read_only ON, Key Vault 임시 허용 삭제, rds-toolbox 삭제, 사전 점검 "훈련 시작 가능 [warm]" |

반영한 것
- failback-rds.sh: REVERSE_TEST=1(시험에서 attach 검사 넘어감), az-sql · rds-sql, 받이 통 DDL을 sql_log_bin=0으로 시도하고 안 되면 GTID 기록, azure-skip(정방향 재연결 전 Azure에서 미리 건너뛰기)
- 복귀 순서: Azure 승격(read_only OFF) → 복제 계정 → ... → cleanup → azure-skip → 정방향 재연결

남은 것
- 운영자 IP를 Key Vault 허용 목록(data_key_vault_allowed_ips)에 정식으로 넣을지 팀과 결정
- RDS에서 sql_log_bin=0 허용 여부 확인(다음 prepare 때 로그로 확인)
- 정방향 재연결 때 GTID 초기화 없이 이어 받기(SKIP_GTID_RESET=1)는 동작 확인

### 전환 · 복귀 실행 스크립트 (2026-12-19 저녁, 웜 분기)

- `dr/failover.sh` (status · 실행): 선언 확인(T2) → EKS 앱 0(원래 개수 저장) → 스위치 DENY → Azure 준비 → 받은 거래 모두 적용 확인 → 복제 중지 → [되돌릴 수 없는 지점, YES_PROMOTE] → read_only OFF(T4) → backend 증설(T3) → verify-failover → Route 53 Azure 정상 대기(T5) → 서비스가 Azure에서 응답(T6)
- `dr/failback.sh`: 복귀 판단(--failback) → 역방향 준비(prepare · attach) → 점검(T7a: Azure 앱 0, read_only ON) → 따라잡기 · verify --before-promote → [되돌릴 수 없는 지점] → detach → 주입 해제 · EKS 앱 복구 → verify --before-switch → 스위치 ALLOW → 스모크(T7b) → 정리(받이 통 · 계정 삭제, azure-skip, 정방향 재연결, read_only ON, Azure 평소 상태, 사전 점검)
- 시각 기록: dr/dr-logs/failover.log, failback.log. 상태 파일 failover-state.env(전환 전 EKS · AKS 개수)
- 파일럿 · 백업 분기는 아직 막아 둠
- failback-rds.sh: RDS에만 있는 거래 중 RDS 내부 heartbeat(mysql.rds_heartbeat2) · 받이 통 · 복제 계정 정리는 손실이 아니므로 빼고 판단한다(앱이 0이어도 RDS가 heartbeat를 몇 분마다 쓴다. 시험에서 417 · 420 · 421 · 422가 heartbeat였다). 데이터 거래가 있을 때만 빠른 길을 막는다
- 실행은 리허설 때. 지금은 문법 검사와 status 확인만 했다

### 나중에 정리할 것

- 맥에서 `terraform init` 하면 각 계층의 `.terraform.lock.hcl` 에 맥용 해시가 추가된다. 팀 파일이므로 DR 작업 커밋에는 넣지 않는다(새로 만든 `azure/dr-switch` 의 lock 파일은 넣는다)
- `deploy/aws/init-replication.sh` 는 `python` 명령을 쓴다. 맥은 `python3` 만 있으므로 `~/dr-work/bin/python` 링크를 PATH에 둔다

- `azure/dr-switch/main.tf` 의 `storage_container_name` 은 azurerm v5에서 없어진다(현재 4.81, 경고만). v5로 올릴 때 `storage_container_id` 로 바꾼다

## 예매 스모크 (2026-12-19)

| 항목 | 내용 |
|---|---|
| 추가 | `dr/verify/smoke.sh`: 세션 쿠키 · CSRF → 로그인(없으면 가입) → 판매 중 회차 → 대기열 입장 → 좌석 1석 선점 → 예매 확정(Idempotency-Key) → 내 예매 확인 → 취소 → 대기열 나가기 |
| 변경 | `dr/verify/verify-lib.sh` smoke_flow 가 smoke.sh 를 부른다(예전 토큰 방식 제거). `dr-verify.env(.example)` 의 LOGIN_PATH · TOKEN · BOOK_* 를 SMOKE_EMAIL · SMOKE_QUEUE_WAIT 로 바꿈 |
| 테스트 계정 | `dr-smoke@nyannyanpunch.cloud`. 비밀번호는 `SMOKE_PASSWORD` 환경 변수로만 넣는다(파일 · git 에 두지 않음) |
| 결과 | AWS(aws-origin) 17:34 1~8 모두 OK. site aws-seoul, 공연 16 회차 35 좌석 5436, 예매 EST3AEYAD8QV 확정 후 취소 |
| 참고 | 실제 DB 에 예매 1건(취소 상태)과 테스트 계정이 남는다 |

## Key Vault 운영자 IP (2026-12-19)

- 시험 기간 동안 운영자 IP 211.194.139.67/32 를 `kv-otuticket-dev-uhyw` 방화벽에 넣어 둔다(`az keyvault network-rule add`).
- Terraform 밖에서 넣은 것이라 azure/core 전체 apply 때 지워질 수 있다. 지워지면 다시 넣는다.
- GitHub Actions 로 넘어갈 때 실행기 IP 방식으로 다시 정한다.

## 진단 DaemonSet (2026-12-19)

| 항목 | 내용 |
|---|---|
| 추가 | `dr/diag/dr-diag.yaml`: EKS 네임스페이스 dr-diag, DaemonSet dr-diag(netshoot v0.13, 노드마다 1개). API 권한 없음, 루트 아님, 읽기 전용 파일 시스템, pod-security restricted |
| 배포 | `kubectl --context dr-aws apply -f dr/diag/dr-diag.yaml` (수동. EKS는 Argo CD 없음. 옮길 때는 EKS 대상 Application 을 따로 만든다) |
| 설정 | dr-check.env APP_SVC_URL=http://backend.ticketing.svc.cluster.local:8080/api/health/writable, IGNORE_USERS="JJY" |
| 결과 | 2a · 2c 파드 Running. 판단 3번: AZ별 VPC DNS · RDS 3306 · backend 쓰기 가능 200, 결론 "리전 공용 기능 정상". 복귀 판단 8번 "두 AZ 진단" OK (PENDING 해소) |

## 트래픽 발생기 (2026-12-19)

| 항목 | 내용 |
|---|---|
| 추가 | `dr/traffic/traffic.py` (표준 라이브러리만). 읽기 1초(/api/version · /api/shows), 예매 15초(로그인 → 대기열 → 1석 선점 → 확정 → 바로 취소) |
| 동작 | 요청마다 새 연결 · DNS 조회(Route 53 전환을 따라감). 401 이면 재로그인, 대기열 토큰이 없으면 다시 줄 섬(Redis 는 복제 안 됨). 확정하면 토큰을 버림(예매로 소진) |
| 기록 | `dr/traffic/logs/<시각>/requests.tsv`(요청별 결과 ok · fail · maint · neterr, 응답 사이트), `reservations.tsv`(예매 코드 · 상태 · 사이트). git 제외 |
| 요약 | `traffic.py summary`: 읽기 기준 첫 실패 · 다시 첫 성공, 사이트 바뀐 시각, 사이트별 확정 수 |
| 계정 | `dr-traffic@nyannyanpunch.cloud`, 비밀번호 TRAFFIC_PASSWORD(없으면 SMOKE_PASSWORD) |
| 결과 | 18:33 1분 시험: 121건 모두 ok, 예매 확정 4 · 취소 4, aws-seoul. 첫 시험에서 확정 뒤 토큰 재사용으로 한 회차씩 건너뛰는 문제를 찾아 고침 |

## heartbeat 기록기 dr-probe (2026-12-19)

| 항목 | 내용 |
|---|---|
| 추가 | `dr/probe/dr-probe.yaml`: EKS dr-diag 네임스페이스 Deployment(mysql:8.4 클라이언트). 연결 하나로 1초마다 RDS `dr_probe.heartbeat` 에 INSERT(UTC_TIMESTAMP(3), site). 하루 지난 줄은 1시간마다 삭제 |
| 추가 | `dr/probe/probe.sh`: setup · status · rpo &lt;T0&gt; · stop · start · rotate |
| RDS | 스키마 dr_probe, 테이블 heartbeat(복제됨). 계정 dr_probe(dr_probe.* INSERT · SELECT · DELETE, REQUIRE SSL)는 `sql_log_bin=0` 으로 만들어 Azure로 넘기지 않음 |
| 비밀 | Secrets Manager `ticketing/dr/probe` → 표준 입력 → RDS 계정 · 쿠버네티스 Secret dr-probe(my.cnf) |
| 연동 | failover.sh 쓰기 차단 때 dr-probe 0, failback.sh EKS 복구 때 1. failback-rds.sh 는 dr_probe 거래를 손실로 세지 않음 |
| 확인 | RDS에서 `SET SESSION sql_log_bin = 0` 가능(관리자). Azure 복제 필터 REPLICATE_WILD_IGNORE_TABLE = mysql.% 등(계정 DDL 은 원래 복제 안 됨) |
| 결과 | 19:01 RDS · Azure 모두 1초 간격 기록, Azure 마지막 줄이 현재보다 0.3~0.9초 뒤(= 복제 지연) |
| 오류와 수정 | 1) SQL 따옴표가 셸 따옴표와 겹쳐 문법 오류, 오류 메시지에 비밀번호 노출 → 따옴표 생성 방식 수정, 오류 출력 가림, rotate 로 비밀번호 교체 2) AWS CLI 출력 끝 줄바꿈이 비밀번호에 섞여 접속 거부 → strip |

## DR 구성 점검 · 처음 세팅 순서 (2026-12-19)

| 항목 | 내용 |
|---|---|
| 추가 | `dr/bootstrap.sh`: status(읽기만) · apply. A 로컬 준비(설정 파일, 실행 권한, 도구, bash 4.4, 컨텍스트) · B Terraform 리소스 확인(스위치, 헬스 체크 3개, 점검 페이지 2곳, App Gateway 502, RDS 아웃바운드) · C Terraform 밖 채우기(Key Vault 운영자 IP, Azure read_only ON, 진단 DaemonSet, dr-probe) · 정방향 복제 · mysql-toolbox 확인 |
| 안전장치 | read_only 는 스위치가 ALLOW 일 때만 ON 으로 바꾼다(DR 진행 중이면 건드리지 않음). B 묶음은 공유 스택이라 apply 하지 않고 스택만 알려 준다 |
| 추가 | `dr/README.md`: 처음 세팅 순서 0~10, 폴더별 역할 |

## DR 단계 지표 DRPhase (2026-12-19)

| 항목 | 내용 |
|---|---|
| 추가 | `dr/phase.sh <0~7>`: CloudWatch us-east-1 `DR/Test` 에 DRPhase 를 실제 단계 시각(--timestamp)으로 올린다. 실패해도 전환을 막지 않음 |
| 연동 | inject.sh T0, failover.sh T2 · T4 · T3 · T5 · T6 로그와 같이 부른다. T1(감지)은 사람이 찍음 |
| 쓰는 곳 | 팀장 dr-watch(시연 감시 화면, cloud-beyond-space/dr-watch)의 회차 기록 자동 찍기 |
| 확인 | 19:57 `phase.sh 0` 올림 성공(운영자 PutMetricData 권한 있음) |
| 한계 | dr-watch 는 60초마다 1분 최댓값을 읽고 알아챈 시각으로 찍는다 → 최대 1~2분 늦고, 같은 1분 안의 T4 · T3 는 하나만 보일 수 있다. 정확한 시각의 원본은 dr/dr-logs/*.log |
| 감시 작업 | Functions 는 팀 Azure → AWS 연동(federation)이 꺼져 있어 보류. 웜으로 정하면 AKS 워크로드 ID로 만든다(웜 리허설 뒤) |

## 평소 백업: RDS 15분 덤프 → Azure Blob (2026-12-19)

| 항목 | 내용 |
|---|---|
| 추가 | `azure/dr-backup/` (새 스택, state key dr/backup/dev): 스토리지 stotudrbkdevdca8(공유 키 · SAS · 공개 끔, 방화벽 NAT EIP 2개만), 컨테이너 rds-dumps, 보관 15m/ 2일 · daily/ 7일, 일시 삭제 7일, 관리 ID id-dr-dump + EKS OIDC 페더레이션(dr-backup:rds-dump), 컨테이너 한정 쓰기 권한 |
| 추가 | `dr/backup/rds-dump.yaml`: EKS 네임스페이스 dr-backup, CronJob */15(UTC). mysqldump --single-transaction(잠금 없음) → gzip → 서비스 계정 토큰 → Entra 토큰 → Blob PUT. 저장된 키 없음 |
| 추가 | `dr/backup/backup.sh` setup · run · status · secret. DB 계정 dr_dump(ticketing SELECT · SHOW VIEW · TRIGGER), sql_log_bin=0 으로 생성, 비밀번호 Secrets Manager ticketing/dr/dump |
| 결과 | 21:39 첫 덤프 350 KB 업로드 rds-dumps/15m/20261219/1239.sql.gz. 이후 15분마다 |
| 오류와 수정 | 1) [client] 의 connect-timeout 을 mysqldump 가 몰라 멈춤 → [mysqldump] · [mysql] 묶음만 2) --set-gtid-purged=ON 은 FLUSH TABLES WITH READ LOCK 이 필요한데 RDS가 막음(관리자도) → GTID 는 넣지 않음(OFF), 덤프 직전 RDS GTID 를 파일 맨 앞 주석에 참고용으로 남김. 잠깐 준 RELOAD 는 회수 3) 운영자 IP 는 스토리지 방화벽에서 뺌(고객 데이터, 바뀌는 IP) |
| 한계 | 백업 전략 복귀는 GTID 가 이어지지 않아 빠른 길(역방향 복제만)을 못 쓰고 느린 길(Azure 덤프로 RDS 다시 채우기)로 간다. DR 중(Azure 가 주 DB)에는 새 덤프가 생기지 않는다(원본이 RDS) |
| 참고 | RDS 자체 백업: 보관 1일, 삭제 방지 꺼짐, 마지막 스냅샷 안 남김, AWS Backup 계획 없음(EFS만). 팀 제안: deletion_protection · final snapshot · delete_automated_backups=false · 보관 7일 |

## 웜 리허설 1회 (2026-12-19 22:05 ~ 22:38 KST)

| 단계 | 시각 (KST) |
|---|---|
| T0 장애 주입 | 22:06:02 |
| T2 선언 | 22:10:53 |
| T4 Azure 승격 · T3 backend Ready | 22:15:06 · 22:15:23 |
| 실제 Route 53 전환(트래픽 Azure 첫 응답) | 22:17:40 |
| T6 서비스 복구(스크립트 기록) | 22:19:46 |
| T7a 복귀 점검 시작 | 22:31:08 |
| RDS 승격 | 22:33:38 |
| 실제 AWS 응답(트래픽) | 22:34:09 |
| T7b 스위치 ALLOW · 복귀 완료 | 22:36:45 |
| 정방향 복제 재연결 · 정리 완료 | 22:37:42 · 22:37:57 |

결과: RPO 사실상 0초(Azure 마지막 heartbeat 13:06:02.257Z), 복귀 데이터 손실 0(예매 2368 · 취소 64 · 체크섬 · 예매좌석 9004 · 회원 3 양쪽 같음), 트래픽 2904건 중 사용자 장애 22:06:12 → 22:17:39(약 11분 30초, 버그로 멈춘 약 5분 포함), 예매 확정 76(AWS 25 · Azure 51) 모두 취소까지 성공, 끝난 뒤 사전 점검 "훈련 시작 가능 [warm]"

리허설 중 고친 것
- failover.sh 5단계: az-sql(-N)에 `\G` 를 써서 필드 이름이 없어 grep 실패 → 메시지 없이 종료. 받은 거래 목록이 비면 확인이 잘못 통과할 수 있었다 → performance_schema 로 읽고 빈 값이면 중단. FROM_STEP 이어하기, EKS 원래 값 기록 덮어쓰기 방지, ERR 줄 표시
- 역방향 복제 1032(spring_session 행 없음): 전환 전에 만든 세션을 Azure가 UPDATE → 빈 받이 통에서 실패 → failback-rds.sh seed(받이 통에 RDS 세션 행 복사, binlog 없음), prepare 가 자동으로 seed, restart 추가. failback.sh FROM_STEP
- traffic.py 요약: 예외 메시지의 탭 · 줄바꿈으로 TSV 가 깨짐 → 한 줄로 정리, 깨진 줄 건너뜀

리허설 뒤 고친 것
- 복귀 점검 중 사용자 화면: Azure도 앱 0이면 Route 53 주 · 보조가 둘 다 비정상 → 주(AWS)로 보냄. 스위치 DENY 로 못 막아 ALB 기본 503(22:31~22:34)과 2차 점검 전 AWS 서비스(22:34~22:36)가 나갔다 → `dr/maintenance/alb.sh`: 팀 Ingress 맨 앞에 "Host = 서비스 도메인 → 고정 응답 503 점검 화면(820바이트)" 규칙을 잠깐 넣는다. aws-origin(Route 53 원본 헬스 체크 · 우리 점검)은 걸리지 않는다. failback.sh 2단계에서 on, 7단계 스위치 ALLOW 뒤 off

남은 것
- verify-failover.sh C11 이 az 확장 설치 질문에서 멈춤(작업 영역 ID 없음), verify-failback.sh DB 조회 · 테이블 이름 · 100줄 unbound variable
- 판단 6번이 CloudWatch 지연으로 장애 시작을 늦게 잡음, failover.sh T5 가 점검 질문 뒤에 찍힘, failback.sh 가 DRPhase 를 안 올림
- 브라우저 연결 재사용으로 DNS 가 바뀌어도 한동안 이전 사이트를 봄
- 22:55 alb.sh 시험: on 20초 안 반영(서비스 도메인 Host 503 + 점검 화면, aws-origin 200), off 뒤 200. 확인은 CloudFront 와 같은 모양(연결 aws-origin, Host 헤더 서비스 도메인)으로 고침(ALB 인증서는 aws-origin 만)
- verify-failover.sh C11: AZ_LA_WORKSPACE_ID 없으면 SKIP. verify 스크립트 "$변수 바로 뒤 한글"(bash 가 이름으로 읽어 unbound) 3곳 ${var} 로

## 리허설 2회 (2026-12-19 23:07 ~ 23:32 KST) · 측정 전 정비

| 단계 | 시각 (KST) |
|---|---|
| T0 · T2 | 23:08:29 · 23:09:50 |
| T4 · T3 | 23:11:54 · 23:12:14 |
| 트래픽 Azure 첫 응답 · T6 | 23:13:49 · 23:13:54 |
| T7a(첫) · RDS 승격 | 23:21:51 · 23:27:41 |
| 스위치 ALLOW · ALB 점검 규칙 뺌(T7b) · 트래픽 AWS 첫 응답 | 23:30:30 · 23:30:47 · 23:30:45 |
| 정리 완료 | 23:32:06 |

결과: 기술 RTO(T6 − T2) 4분 4초, 사용자 장애(트래픽) 23:08:39 → 23:13:48 약 5분 9초, 복귀 점검 약 9분(1032 대응으로 멈춘 시간 포함), 예매 확정 43(AWS 13 · Azure 30) 모두 취소 성공, 끝난 뒤 사전 점검 "훈련 시작 가능 [warm]"
문제: 역방향 복제가 spring_session DELETE 1032 로 멈춤(1회 때 Azure에서 만든 세션이 Azure에만 남아 있다가 만료 삭제) → 받이 통 seed 로도 못 막음. rds_skip_transaction_with_gtid 로 건너뜀

측정 전 정비
- failback-rds.sh skip-session: 받이 통 세션 1032 · 1062 만 그 거래를 빈 거래로(rds_skip_transaction_with_gtid) 넘기고 복제 재시작. 처리 여부는 GTID 로 확인, 세션 외 오류는 멈춤. attach 직후와 failback.sh 3단계 대기에서 자동
- verify-failback.sh: RDS 조회를 rds-toolbox 로, B1 은 performance_schema, B3 테이블 reservations · reservation_seats · users, B4 는 예매 건수 · 최신 id · 취소 · BIT_XOR(CRC32) 체크섬을 양쪽 값과 함께 표시, B5 는 로그 요약, C3 · verify-failover B3 쓰기 시험은 dr_probe.heartbeat
- failover.sh 2단계에서 ALB 점검 규칙을 켠다(NO_WAIT). DR 기간 내내 AWS로 잘못 온 사용자도 점검 화면
- traffic.py: Azure App Gateway 점검 화면(502 + 점검)도 maint 로 센다

## 웜 측정 3회 (2026-12-19 23:40 ~ 12-20 01:20 KST)

공식 값은 스크립트 로그(dr/dr-logs) 기준. dr-watch 는 1분 지표를 60초마다 읽어 자동 T가 10초~1.5분 늦으므로 시연 화면용. 자세한 표는 Notion "DR 웜 측정 결과 (3회)"

| 지표 | 1회 | 2회 | 3회 | 평균 |
|---|---|---|---|---|
| 전체 RTO (T6 − T0) | 441초 | 429초 | 442초 | 437초 |
| 기술 RTO (T6 − T2) | 301초 | 309초 | 296초 | 302초 |
| 판단 시간 (T1 − T0) | 약 140초 | 113초 | 141초 | 약 131초 |
| 사용자 장애 시간 | 417초 | 417초 | 426초 | 420초 |
| RPO | 0초 | 0초 | 0초 | 0초 |
| 페일백 점검 (T7b − T7a) | 287초 | 312초 | 311초 | 303초 |
| 예매 확정 · 취소 | 27 | 38 | 29 | 94, 사라진 · 이중 예매 0 |

측정 중 고친 것
- verify-lib.sh: RDS 조회(rds-toolbox mysql)에 `-D ticketing`. 기본 DB가 없어 B3 · B4 의 RDS 값이 `?` 였다(1회). 1회는 체크섬을 직접 비교하고 승격

## 측정 뒤 정비 (12-20)

- failover.sh 2단계(펜싱: EKS 앱 0, dr-probe 0, ALB 점검 규칙)를 최선 노력으로. 실험의 장애 주입은 NACL 이라 AWS API가 살아 있지만, 리전 전체 장애에서는 scale 이 실패해 ERR trap 으로 전환이 멈췄을 것. 이제 실패하면 경고 · 로그 "AWS 펜싱 못 함" · 상태 파일에 FENCE_FAILED 를 남기고 3단계로 간다. 사용자 차단(스위치 · Route 53)과 Azure 승격은 서울 리전과 무관
- failback.sh: FENCE_FAILED 가 있으면 시작 전에 "DR 기간 AWS 쪽 RDS 쓰기 없음(RDS gtid_executed 가 failover.log 의 RPO 기준보다 늘지 않음)" 확인을 묻는다
- verify-lib.sh: `SKIP_CHECKS`(dr-verify.env). 적은 번호의 FAIL 은 SKIP 으로 바꿔 판정에서 빼고, 판정에 SKIP 목록을 따로 보인다. dev 값 `C4 C5 C7 C9 C10 D2 D5 D8 D9 D11`. prod 는 비운다
- verify-failback.sh D6: EKS 에 argocd 네임스페이스가 없으면 Argo CD 항목은 SKIP (D6 배포 버전 비교는 그대로 판정)
- verify-failover.sh E1: macOS LibreSSL 에 `x509 -ext` 가 없어 늘 FAIL. `-text` 의 SAN 줄로 확인(와일드카드 포함)
- bootstrap.sh: 평소 백업 rds-dump 점검 추가(CronJob 마지막 성공 30분 안 OK, 넘으면 WARN, 없으면 MISSING)
- README: 처음 세팅 순서에 평소 백업(8-1), SKIP_CHECKS, 리전 전체 장애 때 펜싱 설명, 폴더 표에 alb.sh · backup/

## 파일럿 준비 (12-20, 실행 전)

평소 Azure = MySQL(복제 중) · VPN · App Gateway 공인 IP · 스위치 · 백업 스토리지. AKS · App Gateway 는 지워 두고 전환 때 Terraform 으로 다시 만든다. 팀장에게 실제 azure/core 값 · VPN PSK · bootstrap-argocd 실행 방법을 요청했고, 받기 전에는 지우지 않는다(맥의 terraform.tfvars 는 자리표시자, VPN 터널 IP 는 주석이라 그대로 plan 하면 VPN 연결을 지우려 한다)

- dr/pilot/pilot.sh: status · plan · up · down. plan 결과를 JSON 으로 읽어 허용 목록(module.platform, App Gateway, backend federated credential) 밖 변경이 있으면 apply 하지 않는다(가짜 plan 으로 VPN 연결 삭제 · Log Analytics 교체를 막는 것 확인). plan 파일은 비밀 값이 들어 있어 apply 뒤 지운다. up 은 kubeconfig(dr-azure) → kubelogin → bootstrap-argocd apply → SecretProviderClass mysql-admin · frontend Ready 대기 → mysql-toolbox → 접속 확인. down 은 Azure read_only ON · backend 0 일 때만, 공인 IP 는 남긴다. 시각은 dr-logs/pilot.log
- failover.sh 4단계 [pilot]: PSK 확인 → pilot.sh up. AKS 가 이미 있으면 재생성은 건너뛴다
- failback.sh 10단계 [pilot]: 정방향 재연결 뒤 mysql-toolbox 삭제 → pilot.sh down → 사전 점검 → rds-toolbox down
- failback-rds.sh az-sql: AKS mysql-toolbox 가 없으면 EKS rds-toolbox → VPN → Azure MySQL 사설 IP. 관리자 비밀번호는 Key Vault → 표준 입력(base64) → Pod 안 임시 파일(인자 · 화면에 안 남김). AZ_SQL_RAW=1 은 -N -B 없이. az-path 는 지금 쓰는 경로(aks/eks)
- dr-lib.sh azure_replica_direct: 같은 대체 경로로 SHOW REPLICA STATUS
- bootstrap.sh [pilot]: dr-azure 컨텍스트는 INFO, kubelogin · PSK · PILOT_TFVARS · 파일럿 평소 상태 점검, 복제 확인은 rds-toolbox 경로
- README "파일럿 라이트" 절, 폴더 표에 pilot/

## 파일럿 준비 반영: 팀장 dr-handoff (12-20)

팀장이 재생성 경로 답변(dr-handoff: REPORT, tfvars, psk-env · psk-to-keyvault · core-plan · argocd-apply)을 줬다
- azure/core/terraform.tfvars · env.dev.tfvars: 관리자 object ID 와 VPN 터널 IP 두 값만 옮겼다(맥에만 있는 dr_appgw_error_page_url 유지, 파일은 git 제외, 이전 파일은 dr-logs/*.bak-20261220)
- pilot.sh plan: 터널 IP · object ID 자리표시자 검사, Key Vault 허용 IP 를 현재 목록 + 이 PC 로 -var 전달(안 넘기면 전부 지워짐). PILOT_TFVARS 는 뺐다
- pilot.sh up: core apply 1차 실패 시 plan 검사부터 한 번 더(팀장: DCR 400 은 재시도로 통과), Argo CD 는 plan 이 "2 to add" 일 때만 apply, 앱은 대기 overlay 를 kubectl apply -k (앱 저장소 main 에 AKS overlay 없음, PILOT_APP_OVERLAY)
- pilot.sh down: ticketing 네임스페이스 → bootstrap-argocd destroy → AKS → App Gateway 순서(PDB 로 노드 풀 삭제 실패 이력, AKS 먼저 지우면 Argo state 꼬임)
- PSK 는 Azure VPN 연결 리소스에서 psk-env.sh 로 읽는다(서울 무관). 따로 보관할 필요는 연결을 지울 때만
- bootstrap [pilot]: azure/core 실제 값 · 앱 overlay 점검
- dr/pilot/aks-standby: 앱 저장소에 AKS overlay 가 없어(모든 브랜치 확인) 웜 대기 AKS 에서 뜬 구성(snapshot-aks.sh)을 정리한 overlay. Deployment backend 0 · frontend 2, Service 2, Ingress(App Gateway, appgw-tls), ConfigMap, ServiceAccount(워크로드 ID), SecretProviderClass 2(Key Vault 참조, 비밀값 없음), PDB. kustomize 생성기 잔여 ConfigMap 은 뺐다. 이미지 2a1267b 고정, migrate Job 없음. pilot.sh up 의 기본 overlay
- 파일럿 리허설(12-20 13:36): pilot.sh down 14분 22초(네임스페이스 44초, Argo CD 50초, AKS 6분 33초, App Gateway 6분 13초), 공인 IP 유지. up 의 plan 검사가 apiserver 서브넷 update 로 멈춤 → 내용은 위임(Microsoft.ContainerService/managedClusters) 다시 걸기뿐(AKS 삭제 때 Azure 가 푼 것, 9개 속성 그대로). 검사에 "apiserver 서브넷은 위임만 바뀔 때 허용" 조건 추가(주소 범위 등이 바뀌면 여전히 멈춤, 가짜 plan 으로 확인)
- 파일럿 리허설 up(12-20 13:56:48 ~ 14:15:45, 18분 57초): plan 검사 통과(허용 12건) → apply 10 add · 2 change · 3 destroy(App Gateway 10분 19초 → AKS 4분 19초 → 노드 풀 1분 41초, 역할 할당 30초 안팎, DCR 오류 없음) 14:13:48 → kubeconfig · 노드 Ready 2 → Argo CD 1분 18초 → 앱 대기 overlay → frontend Ready 11초 → mysql-toolbox Ready · Azure MySQL 접속 22초
- 리허설 확인: 재생성 뒤 AGIC 가 App Gateway 에 리스너 · 인증서 appgw-tls · frontend 풀을 반영하는 데 약 4분(overlay 14:15:12 → 반영 완료 14:19:28, 한 번 1분 52초). 그 전에는 App Gateway 443 이 000. 반영 뒤 / 200, /api 502(backend 0, 점검 페이지). dr-watch 는 kube/aks.yaml 에 옛 AKS 주소를 들고 있어 "연결 안 됨" → pilot.sh up 이 재생성 뒤 dr-watch setup-kube 를 돌리게 함
- 파일럿 평소 상태로 2번째 down(14:21:06 ~ 14:33:47, 12분 41초). dr-check.env · dr-verify.env STRATEGY=pilot
- 파일럿 평소 점검(12-20 14:36): EKS rds-toolbox → VPN 경로로 Azure 복제 IO · SQL ON, heartbeat 0초 확인(--defaults-file 수정 뒤 첫 실사용). precheck "훈련 시작 가능 [pilot]". bootstrap 의 App Gateway 502 오류 페이지 항목은 파일럿 평소(App Gateway 없음)에 tfvars 의 dr_appgw_error_page_url 을 확인하도록 수정
- failover.sh: 7단계(backend 증설) 뒤 App Gateway 직접 /api/health/writable 200 을 최대 10분 기다린 뒤 1차 점검(파일럿은 AGIC 반영 지연, 웜은 바로 통과)
- failover.sh 시작 검사가 pilot 을 막고 있던 것(웜부터 검증할 때 넣은 것) 해제. backup 만 막음
- failover.sh 2단계가 파일럿에서 말없이 끝남: 전환 전 값 기록 중 AKS(없음) 조회 실패가 pipefail 로 종료, ERR trap 은 함수 안이라 안 찍힘. AKS 조회에 || true, failover · failback · pilot.sh 에 set -E(오류 메시지가 함수 안에서도 나오게)
- traffic.py: 대기열 입장이 409(NOT_ON_SALE, 고른 회차 판매 종료)면 다음 차례에 판매 중인 회차를 다시 고름. 파일럿 2회차 16:20 부터 Azure 예매가 이 이유로 실패(Azure 응답 · 로그인은 정상)
- 앱 문제 재현(파일럿 2회차): 복귀(T7b 16:31:58) 직후 16:32:01 부터 트래픽 발생기의 /api/auth/me 가 Tomcat 500(세션 쿠키를 들고 있는 요청만, 읽기 · 비로그인 요청은 200). 낮에 브라우저에서 본 "모든 API 500" 과 같은 현상. DR 기간에 Azure 에서 갱신된 세션이 복귀 뒤 RDS 세션 테이블과 맞지 않아 생기는 것으로 추정(세션 테이블은 사이트 간 맞추지 않기로 했음). 사용자에게는 복귀 뒤 재로그인이 아니라 500 으로 보인다 → 앱 팀 요청 거리
- traffic.py: /api/auth/me 가 500 을 3번 연속 내면 세션 쿠키를 버리고 새로 시작(book.session_reset 으로 기록). 그 전 500 은 fail 로 남겨 영향 횟수를 센다

## 파일럿 측정 3회 완료 (12-20)

- 파일럿 3회차(T0 16:55:14): 재생성 17:00:44 ~ 17:18:40(17분 56초), T6 17:22:40, 전체 RTO 1646초 · 기술 RTO 1473초 · 판단 163초, 사용자 장애 1639초, 페일백 점검 292초, B4 같음(2662 | 2662 | 358 | 584920646), 예매 71(AWS 53, Azure 18) 사라진 · 이중 0. 스크립트 오류 없음. T6 뒤 약 2분 만에 복귀. 복귀 뒤 삭제 14분 9초. RPO 0초(계산 −0.247초, 마지막 heartbeat 07:55:14.247Z)
- 파일럿 3회 평균: 전체 RTO 1685초 · 기술 RTO 1474초(웜 302초보다 약 19.5분 김, 거의 모두 재생성), RPO 0, 페일백 점검 316초, 예매 손실 0
- 복귀 뒤 세션 500 이 3회차에는 안 보임: 트래픽 발생기가 장애 동안 점검 503 까지 5xx 로 세어 세션을 계속 버려서 DR 세션을 들고 복귀하지 않았다(재현 조건이 안 만들어진 것, 앱 문제가 사라진 것 아님)
- traffic.py: /api/auth/me 의 500 만 세션 초기화 횟수로 센다. 502 · 503(점검) 은 쿠키를 유지
- 측정 결과 Notion: DR 파일럿 측정 결과 (3회), 최종 문서 7장 표에 파일럿 3 · 평균 행

## VPN 연결이 azure/core 에서 빠짐: dr/ 스크립트의 PSK · 터널 IP 검사 제거 (2026-12-31)

작성: Azure 담당 (DR 담당이 쓴 dr/ 를 Azure 쪽 설계 변경에 맞춰 고쳤다. 훈련으로 돌려 보지는 않았다)

### 왜

- VPN 연결(로컬 네트워크 게이트웨이 `OverTheUniverse-TicketService-dev-lgw-aws-t1` · `OverTheUniverse-TicketService-dev-lgw-aws-t2`, 연결 `OverTheUniverse-TicketService-dev-cn-aws-t1` · `OverTheUniverse-TicketService-dev-cn-aws-t2`)을 `azure/core` 에서 뺀다. 연결은 사람이 직접 만들고 Terraform · 워크플로는 만들지도 지우지도 않는다. Azure 의 리소스 이름은 그대로다
- `azure/core` 는 VPN Gateway `OverTheUniverse-TicketService-dev-vpngw-main` 과 그 공인 IP 만 만든다. 변수 `infra_vpn_aws_tunnel_ips`, `infra_vpn_shared_keys` 는 `azure/core` 에서 없어진다
- 터널 IP 와 PSK 는 사람이 넘겨받아 Azure 에 직접 넣는다. 파일 · git · GitHub secret 에 두지 않는다. GitHub secret `TF_VAR_INFRA_VPN_SHARED_KEYS` 는 지운다
- 그래서 dr/ 스크립트가 "PSK 환경 변수가 있어야 한다", "env.dev.tfvars 에 t1 · t2 IP 줄이 있어야 한다" 로 멈추던 검사는 더 만족시킬 수 없다. 그 검사와 설명만 뺐다. 나머지 동작은 그대로다

### 바꾼 것

| 파일 | 내용 |
| --- | --- |
| `dr/pilot/pilot.sh` | 머리말 "필요한 것" 에서 VPN 터널 IP · `TF_VAR_infra_vpn_shared_keys` 설명 3줄을 빼고 "VPN 연결은 사람이 직접 만든다" 한 줄로 바꿈. `plan()` 에서 PSK 검사 1줄과 t1 · t2 터널 IP 검사(for 4줄)를 뺌. `{MY_OBJECT_ID}` 검사는 그대로. `up()` 의 주석 "plan 파일에는 PSK 등 비밀 값" → "plan 파일에는 비밀 값" |
| `dr/failover.sh` | 4단계 pilot · backup 분기의 PSK 검사 2줄을 뺌 |
| `dr/backup-strategy/backup-strategy.sh` | 머리말의 `TF_VAR_infra_vpn_shared_keys` 줄, `cmd_mysql_up` 의 PSK 검사 1줄을 뺌 |
| `dr/bootstrap.sh` | [pilot] 의 "VPN PSK" 항목을 뺌. "azure/core 실제 값" 항목은 관리자 object ID 자리표시자만 본다(t1 IP 줄 검사 제거, 문구도 맞춤) |
| `dr/README.md` | 처음 세팅 순서 1번, 파일럿 라이트 "준비" 행, PSK · depends_on 설명 2줄을 새 구조로 고침 |

바꾸지 않은 것: `pilot.sh` · `backup-strategy.sh` 의 plan 검사 허용 목록. VPN 리소스가 `azure/core` 에 없어도 허용 목록은 원래 VPN 을 포함하지 않았으므로 그대로 맞다. `azure/core` 에 남는 VPN Gateway · 공인 IP 가 바뀌는 plan 은 지금처럼 "허용 밖 변경" 으로 멈춘다.

### 검증

- 고친 스크립트 4개 `bash -n` 통과. shellcheck 는 이 PC 에 없어 돌리지 않았다
- 실제 실행(`pilot.sh plan`, 전환 훈련)은 하지 않았다. 이 기록을 쓴 시점에 `azure/core` 변경은 아직 적용 전이고 VPN 연결도 아직 만들지 않았다
- `azure/core` 에 옛 변수가 남아 있는 동안 고친 `pilot.sh plan` 을 돌리면 PSK · 터널 IP 검사 없이 plan 까지 간다. 이때 VPN 연결을 바꾸거나 지우는 plan 이 나와도 plan 검사가 "허용 밖 변경" 으로 멈추고 apply 하지 않는다
