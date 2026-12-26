# 백업 전략 (STRATEGY=backup)

평소 Azure에는 MySQL · AKS · App Gateway 가 없고, 15분마다 뜨는 RDS 덤프(`stotudrbkdevdca8` / `rds-dumps/15m/`)만 있다. 전환 때 MySQL과 AKS · App Gateway 를 만들고 덤프를 복원한다. 복귀는 느린 길(Azure 덤프로 RDS 다시 채우기)이다. 덤프에 GTID 가 없어서(RDS 가 FLUSH TABLES WITH READ LOCK 을 막음) 역방향 복제를 붙일 수 없기 때문이다.

판단 규칙(dr/check)은 바꾸지 않는다. 0번 · 5번의 덤프 나이는 감시 작업 지표(`LastDumpAgeMinutes`)가 없으면 rds-dump CronJob 의 마지막 성공 시각으로 직접 본다(기준 `MAX_DUMP_AGE` 는 그대로).

## 회차 순서

| 단계 | 명령 | 비고 |
|---|---|---|
| 준비 | `dr-check.env`, `dr-verify.env` 에 `STRATEGY=backup`, `IGNORE_USERS="HSM"` | |
| 복원 리허설 (측정 전 1회) | `./dr/backup-strategy/backup-strategy.sh rehearse` | **카톡방 공지 뒤.** 지금 복제 중인 MySQL 은 그대로 두고 임시 서버(`<서버>-rh`)를 같은 서브넷 · 사설 DNS · SKU · 관리자 비밀번호로 만들어 최신 덤프를 복원한다. 생성 · 받기 · 복원 시간을 남기고 끝나면 임시 서버를 지운다. 멈췄으면 `rehearse-down` |
| 평소 상태로 | `./dr/backup-strategy/backup-strategy.sh down` | **카톡방 공지 뒤.** AKS · App Gateway 가 있으면 `pilot.sh down` 먼저, 그다음 Azure MySQL 삭제 |
| 사전 점검 | `./dr/backup-strategy/backup-strategy.sh status` → `./dr/check/dr-status.sh --precheck` | "훈련 시작 가능 [backup]" |
| 장애 · 판단 · 선언 | 웜 · 파일럿과 같다 | |
| 전환 | `./dr/failover.sh` | 4단계 `up`(MySQL 재생성 → pilot.sh up), 5단계 `fetch` → `restore`. RPO 기준 = 덤프 시각 |
| 복귀 | `./dr/failback.sh` | 1 스냅샷 · 추출 → 2 T7a → 3 `azure-dump` → 4 `rds-refill` + 데이터 확인 → … → 9 `cleanup` |

각 하위 명령은 따로 실행할 수도 있다: `status`, `dump-age`, `down`, `mysql-up`, `up`, `fetch`, `restore`, `rds-snapshot`, `rds-extract`, `azure-dump`, `rds-refill`, `cleanup`, `rehearse`, `rehearse-down` (설명은 스크립트 머리말).

## 기록

- `dr/dr-logs/backup.log`: 시각 (MySQL 재생성 시작 · 끝, 덤프 받기, 복원 시작 · 끝, 덮어쓰기)
- `dr/dr-logs/backup-rehearsal.env`: 리허설 기록(측정 기록과 따로)
- `dr/dr-logs/backup-restore.env`: 덤프 이름 · 덤프 시각(RPO 기준) · 복원 초 · RDS 스냅샷 · RDS에만 있던 예매 건수
- RPO = T0 − 덤프 시각. 사라진 예매 = 덤프 시각 뒤에 확정된 예매(트래픽 발생기 기록과 대조). 이중 예매는 0이어야 한다

## 지켜야 할 것

- 덤프 · 추출 파일은 고객 데이터다. 저장소 밖(`BACKUP_WORK`, 기본 `~/dr-work/backup`)에 두고, `cleanup` 이 덤프를 지운다. RDS에만 있던 예매 파일은 대조가 끝나면 지운다
- 자원 삭제(`down`, `cleanup`)와 측정은 카톡방 공지 뒤에 한다

## 팀과 정한 것 (2026-12-20, 정진영)

- 덤프 나이 기준 30분 유지 (15분 주기라 한 번 놓쳐도 통과, bootstrap 점검과 같은 값)
- MySQL 을 지우고 azure/core 에서 MySQL 자원만 target 으로 다시 만든다. plan 검사는 백업용 허용 목록(MySQL 서버 · DB · GTID 스크립트 · 서버 파라미터)을 따로 쓰고, 그 밖의 변경(VPN, Key Vault, 네트워크)이 있으면 apply 하지 않는다. `azurerm_public_ip` 가 지워지는 plan 이면 바로 멈춘다(팀장 규칙)
- 서버를 만든 뒤 `lower_case_table_names` 가 1 인지 확인한다(만들 때만 정해지고 Azure 기본값이 1). `mysql-up` · `rehearse` 가 확인하고 아니면 멈춘다
- 복원 리허설은 임시 서버로 한다
- 측정 뒤 최종 상태는 팀 평소 상태(웜: AKS 있고 MySQL 복제 중)를 제안, 최종은 현수님 결정

## 아직 정하지 않은 것 (팀 확인)

- **덤프를 꺼내는 길**은 8단계 방침을 따른다: 평소 운영자 IP는 방화벽에 넣지 않고, `fetch` 때만 잠깐 넣어 받고 바로 뺀다(`FETCH_VIA=pc`, 기본). 넣는 시간도 RTO에 들어간다. 서울이 살아 있을 때는 예비로 EKS 임시 Pod 길(`FETCH_VIA=eks`)도 있다
- **MySQL 재생성과 AKS 재생성의 순서.** 같은 Terraform state 라 동시에 apply 할 수 없어 지금은 차례로 한다(MySQL → pilot.sh up). 한 번의 apply 로 묶으면 RTO 가 줄지만 pilot.sh 의 plan 검사(MySQL 변경 금지)를 바꿔야 한다
- **MySQL 재생성 뒤 바로 같은 이름을 쓸 수 있는지.** 리허설은 임시 서버라 확인하지 못한다. 측정 1회차의 `down` → `mysql-up` 이 첫 확인이다 (복제 경보는 `data_mysql_alert.enabled = false` 라 자원이 없다)
- **Key Vault 방화벽 운영자 IP.** `mysql-up` 의 plan 과 `rehearse` 가 관리자 비밀번호를 읽으려면 필요하다(현수님 확인 중)
- **측정이 끝난 뒤 최종 상태(현수님 결정).** 웜 · 파일럿으로 돌리려면 정방향 복제를 처음부터 다시 건다(RDS 덤프 → Azure 복원 → `mysql-replication-start.sh`, read_only ON)
