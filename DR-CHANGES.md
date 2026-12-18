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

### 나중에 정리할 것

- `azure/dr-switch/main.tf` 의 `storage_container_name` 은 azurerm v5에서 없어진다(현재 4.81, 경고만). v5로 올릴 때 `storage_container_id` 로 바꾼다
