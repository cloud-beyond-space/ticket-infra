# 장애 전환 · 복귀 runbook

AWS(서울)가 주 사이트, Azure(Korea Central)가 대기(warm standby)다. 이 문서는 전환(AWS → Azure)과 복귀(Azure → AWS, 흐름 10)의 순서와 담당을 적는다.

- 자동 전환 함수의 구조 · 설정: `functions/README.md`의 "장애 전환 함수"
- 대기 · 활성 overlay의 차이: `apps/ticket/k8s/overlays/aks-standby/README.md`
- 스크립트: `core/modules/data/scripts/` (`mysql-replication-*.sh`, `mysql-failback-*.sh`)

실제 환경에서 끝까지 해 본 절차가 아니다. [5장](#5-확인-필요)의 항목은 모의 훈련에서 먼저 확인한다.

## 0. 먼저 알아야 하는 것

**경고 — 건너뛰지 않는다**

1. **승격은 되돌릴 수 없다.** Azure MySQL의 복제를 끊고 Azure에 쓰기가 한 건이라도 생기면 RDS와 데이터가 갈라진다. "다시 복제본으로 붙이기"로는 돌아가지 못한다. 돌아가는 길은 3장의 복귀 절차뿐이고, RDS를 Azure 덤프로 다시 채워야 한다.
2. **DNS가 스스로 AWS로 돌아가면 쓰기가 양쪽으로 갈린다.** 전환 뒤의 RDS에는 Azure에서 생긴 예매가 없다. AWS 상태 확인이 다시 성공했다고 Route 53이 DNS를 되돌리면, 일부 사용자는 RDS에 쓰고 일부는 Azure MySQL에 쓴다. 합칠 방법이 없다. DNS 복귀는 3.1의 5번에서 사람이 한다. AWS팀이 자동 복귀를 막아 두었는지 평소에 확인한다.
3. **복제를 끊기 전에 앱을 올리지 않는다.** 복제가 걸린 채로 backend · migrate가 Azure MySQL에 쓰면 복제가 깨지고 데이터가 어긋난다. 순서는 항상 "복제 해제 → Argo CD 활성"이다.
4. **복제를 다시 걸기 전에 앱을 내린다.** 복귀 때는 반대로 "Argo CD 대기(backend 0개) → 복제 시작"이다.
5. 전환 시점에 RDS에 닿지 않으면 마지막으로 복제된 시점 이후의 데이터는 Azure에 없다(RPO). 끊기 직전의 `Seconds_Behind_Source`가 NULL이면 얼마나 잃었는지 Azure에서는 알 수 없다.

**상태**

| 상태 | Azure MySQL | Argo CD `ticketing` 경로 | backend | DNS |
|---|---|---|---|---|
| 대기 | RDS의 복제본(data-in) | `k8s/overlays/aks-standby` | 0개 | AWS |
| 활성 | 주 DB(복제 없음) | `k8s/overlays/aks` | 2개 | Azure |

**공통 준비** — 스크립트는 VNet 안의 호스트나 VPN으로 이어진 PC에서 실행한다(MySQL은 사설 IP만 있다).

```bash
cd infra-azure/core
terraform output -json mysql_replication_env     # RG · SERVER · KEY_VAULT
export RG=<rg> SERVER=<server> KEY_VAULT=<kv>
cd modules/data/scripts
```

## 1. 자동 전환 (AWS → Azure)

`FAILOVER_DRY_RUN = false`일 때만 일어난다. 기본은 dry-run이다.

| 순서 | 누가 | 일어나는 일 |
|---|---|---|
| 1 | Route 53 | AWS ALB 상태 확인이 실패한다. DNS 장애 전환 레코드가 Azure App Gateway로 바뀐다 |
| 2 | CloudWatch (us-east-1) | 상태 확인 지표 경보가 ALARM이 된다. 조건은 DNS 전환보다 엄격하다(더 오래 실패해야 한다) |
| 3 | SNS | 경보가 토픽에 알림을 보내고, HTTPS 구독이 Azure 함수 `Failover`를 부른다 |
| 4 | 함수 | 함수 키 · 토픽 · 서명 · 상태(ALARM) · 시각을 확인한다. 마커 Blob `failover-state/failover.json`을 만든다 |
| 5 | 함수 `STOP_REPLICATION` | Azure MySQL에서 `CALL mysql.az_replication_stop` → `CALL mysql.az_replication_remove_master`. 끊기 직전 상태와 `gtid_executed`를 마커에 적는다 |
| 6 | 함수 `SWITCH_ARGOCD` | root Application의 자동 동기화를 끄고, `ticketing`의 경로를 `k8s/overlays/aks`로 바꾼다 |
| 7 | Argo CD | `migrate` Job을 만들고 backend를 0 → 2개로 올린다(Ready까지 1분 안팎, 노드가 늘어나면 더) |
| 8 | Azure팀 | [1.1](#11-전환-뒤에-사람이-할-일)을 한다 |

1과 2 사이에는 사용자가 Azure로 오지만 backend가 없어 `/api/*`가 502다. 경보 조건을 엄격하게 둔 대가다.

함수가 실패하면 SNS가 다시 보내고, 다음 호출이 실패한 단계부터 잇는다. 그래도 안 되면 [2장](#2-수동-전환-자동-전환이-안-됐을-때)으로 한다.

```bash
# 마커(전환 기록) 보기. 단계별 DONE · FAILED 와 gtid_executed 가 있다
az storage blob download --auth-mode login --account-name <storage 계정> \
  --container-name failover-state --name failover.json --file /dev/stdout
```

### 1.1 전환 뒤에 사람이 할 일

| 순서 | 누가 | 할 일 |
|---|---|---|
| 1 | Azure팀 | [4장](#4-확인-명령)의 "활성" 확인을 한다. 마커의 `gtid_executed`를 기록해 둔다(복귀 기준) |
| 2 | Azure팀 | **Git을 활성으로 맞춘다.** 함수는 클러스터만 바꿨고 Git(`k8s/argocd/`)은 아직 대기다. Ticket 저장소에서 "대기 → 활성" commit을 올린다(아래) |
| 3 | Azure팀 | 2가 main에 들어간 것을 확인한 **뒤에** root Application의 자동 동기화를 다시 켠다(아래). 순서를 바꾸면 root가 `ticketing`을 대기로 되돌려 backend가 0개가 된다 |
| 4 | Azure팀 | 복제 경보를 끈다: `data_mysql_alert.enabled = false`로 apply(복제가 없으니 IO · SQL 경보가 계속 울린다) |
| 5 | Azure팀 | 동기화 방향을 주 사이트 기준으로 바꾼다: `integration_sync.blob_delete_enabled = true`로 apply |
| 6 | AWS팀 | DNS가 Azure를 가리키는지, **자동 복귀가 막혀 있는지** 확인한다. AWS 쪽 쓰기 경로(EKS backend)가 살아나도 열지 않는다 |
| 7 | 양 팀 | 전환 시각 · 잃은 구간(RPO) · 마커 내용을 기록한다 |

```bash
# 2. Git을 활성으로 (Ticket 저장소). 두 git mv 를 한 commit 에 넣는다
git mv k8s/argocd/ticket-standby.yaml k8s/argocd/ticket-standby.disabled.yaml
git mv k8s/argocd/ticket.disabled.yaml k8s/argocd/ticket.yaml
git commit -m "argocd: active" && git push

# 3. root 자동 동기화 다시 켜기 (값은 bootstrap-argocd/values/argocd-apps.yaml 과 같다)
kubectl -n argocd patch application root --type merge \
  -p '{"spec":{"syncPolicy":{"automated":{"prune":true,"selfHeal":true,"allowEmpty":true}}}}'
kubectl -n argocd get application root ticketing \
  -o custom-columns=NAME:.metadata.name,PATH:.spec.source.path,SYNC:.status.sync.status,HEALTH:.status.health.status
```

## 2. 수동 전환 (자동 전환이 안 됐을 때)

dry-run 중이거나, 함수가 실패했거나, 경보 없이 사람이 전환을 결정했을 때다. 함수와 같은 일을 같은 순서로 한다.

| 순서 | 누가 | 할 일 | 명령 |
|---|---|---|---|
| 1 | 양 팀 | 전환을 결정한다 | |
| 2 | Azure팀 | 마커가 있으면 어디까지 됐는지 본다. DONE인 단계는 건너뛴다 | 1장의 `az storage blob download` |
| 3 | Azure팀 | (RDS에 닿으면) 복제 지연을 본다. AWS팀이 RDS 쓰기를 멈출 수 있으면 멈추고 지연 0을 기다린다 | `./mysql-replication-status.sh` |
| 4 | Azure팀 | 복제를 끊는다. 출력의 `gtid_executed`를 기록한다 | `./mysql-replication-stop.sh` |
| 5 | Azure팀 | Argo CD를 활성으로 바꾼다. GitHub에 닿으면 Git으로, 안 닿으면 patch로 | 아래 |
| 6 | Azure팀 | 확인한다 | [4장](#4-확인-명령) |
| 7 | AWS팀 | DNS를 Azure로 돌리고 자동 복귀를 막는다 | Route 53 |
| 8 | Azure팀 | [1.1](#11-전환-뒤에-사람이-할-일)의 4 ~ 7 | |

**4를 5보다 반드시 먼저 한다.**

```bash
# 5-가. Git으로 (권장. root 자동 동기화를 건드리지 않는다). 1.1 의 "Git을 활성으로" commit 과 같다
#       동기화는 최대 3분 걸린다. 바로 반영: argocd app sync root && argocd app sync ticketing

# 5-나. GitHub에 닿지 않을 때. 함수가 하는 것과 같다. 나중에 1.1 의 2 · 3 을 한다
kubectl -n argocd patch application root --type merge -p '{"spec":{"syncPolicy":{"automated":null}}}'
kubectl -n argocd patch application ticketing --type merge -p '{"spec":{"source":{"path":"k8s/overlays/aks"}}}'
```

수동으로 전환한 뒤에는 자동 전환이 겹치지 않게 한다. 함수가 나중에 불려도 두 단계 모두 "이미 됨"으로 끝나지만(멱등), 전환 뒤 복귀를 준비하는 동안에는 `FAILOVER_DRY_RUN = true`로 둔다.

## 3. 복귀 (Azure → AWS, 흐름 10)

AWS가 복구된 뒤 한다. 급한 일이 아니다. 점검 시간을 잡고 한다. Azure에서 생긴 데이터를 RDS로 옮기고(덤프 + 복제로 따라잡기), 쓰기를 멈춘 뒤 주 사이트를 바꾼다.

```text
Azure MySQL(원본) ──binlog, 3306/TLS──▶ VPN ──▶ RDS(복제본)      ← 복귀 중
RDS(원본)         ──binlog, 3306/TLS──▶ VPN ──▶ Azure MySQL(복제본) ← 복귀 뒤(평소 상태)
```

| 순서 | 누가 | 할 일 | 명령 · 확인 |
|---|---|---|---|
| 1 | AWS팀 | AWS를 복구한다. RDS를 받을 준비를 한다: MySQL 8.4, `gtid_mode = ON`, `lower_case_table_names = 1`, 앱 DB(`ticketing`)는 비운다. EKS backend는 **내려 둔다.** DNS 자동 복귀는 계속 막아 둔다 | RDS에 쓰는 것이 없어야 한다 |
| 2 | Azure팀 | 복제 계정을 만들고 넘길 값을 출력한다. `binlog_expire_logs_seconds`가 0이면 먼저 올린다(`data_mysql.binlog_expire_logs_seconds`, RDS가 붙을 때까지 걸리는 시간보다 길게) | `./mysql-failback-prepare.sh` |
| 3 | Azure팀 | 복제 계정 비밀번호를 AWS팀에 전달한다. 화면에 나오지 않는다. Key Vault `azure--mysql-failback-repl-password`에서 꺼내 팀이 정한 안전한 경로로 준다(메신저 · 메일 · 티켓에 붙이지 않는다) | |
| 4 | Azure팀 | 덤프를 뜬다. 서비스 중에 떠도 된다(잠그지 않는다). 출력의 기준 GTID와 sha256을 같이 넘긴다. 덤프에는 고객 데이터가 있다. 전달 뒤 지운다 | `./mysql-failback-dump.sh` |
| 5 | AWS팀 | 덤프를 RDS에 복원한다. 덤프 안의 GTID는 주석이라 그대로 복원된다 | sha256 확인 → `gunzip -c <덤프> \| mysql …` |
| 6 | AWS팀 | RDS에 "덤프의 기준 GTID까지는 이미 있다"고 알려 주고, Azure MySQL을 원본으로 지정해 복제를 시작한다(GTID 자동 위치, TLS). Azure 내부 테이블은 복제에서 뺀다(`mysql.__%`) | `mysql.rds_set_external_source_gtid_purged` → `mysql.rds_set_external_source_with_auto_position(<source_host>, 3306, <계정>, <비밀번호>, 1, 0)` → `mysql.rds_start_replication` |
| 7 | 양 팀 | RDS가 따라잡는지 본다 | AWS: RDS에서 `SHOW REPLICA STATUS\G`의 IO · SQL = Yes, `Seconds_Behind_Source` = 0. Azure: `./mysql-failback-status.sh`에 `Binlog Dump GTID`가 보인다 |
| 8 | 양 팀 | **점검 시작.** 아래 [3.1](#31-점검-시간-안에-하는-일)을 순서대로 한다 | |
| 9 | Azure팀 | 복제 계정과 비밀번호를 지운다 | `CLEANUP=1 ./mysql-failback-status.sh` |
| 10 | Azure팀 | Azure MySQL을 다시 RDS의 복제본으로 만든다. 3.1의 4번에서 받은 RDS `gtid_executed`를 `GTID_SET`으로 준다 | `./mysql-replication-start.sh` (머리말의 입력 참고) |
| 11 | Azure팀 | 복제 상태를 확인하고 경보 · 동기화 방향을 되돌린다: `data_mysql_alert.enabled = true`, `integration_sync.blob_delete_enabled = false` | `./mysql-replication-status.sh` |
| 12 | Azure팀 | 자동 전환을 다시 받게 한다 | [3.2](#32-자동-전환-다시-켜기) |

### 3.1 점검 시간 안에 하는 일

이 구간에는 서비스가 멈춘다. 순서가 바뀌면 데이터가 갈라진다.

| 순서 | 누가 | 할 일 | 명령 · 확인 |
|---|---|---|---|
| 1 | Azure팀 | Azure 쪽 쓰기를 멈춘다: Argo CD를 대기로 바꾼다(Ticket 저장소 "활성 → 대기" commit). root 자동 동기화가 켜져 있어야 한다(1.1의 3) | `kubectl get deploy backend -n ticketing`이 0/0, `migrate` Job 없음 |
| 2 | Azure팀 | 마지막 `gtid_executed`를 출력해 AWS팀에 준다. 이 뒤로 값이 바뀌면 안 된다(두 번 실행해 같은지 본다) | `./mysql-failback-status.sh` |
| 3 | AWS팀 | RDS의 `Executed_Gtid_Set`이 2의 값을 모두 포함하고 지연이 0인지 본다. 맞으면 RDS의 복제를 끊는다 | `SHOW REPLICA STATUS\G` → `mysql.rds_stop_replication` → `mysql.rds_reset_external_source` |
| 4 | AWS팀 | **쓰기를 열기 전에** RDS의 `gtid_executed`를 기록해 Azure팀에 준다(Azure를 다시 복제본으로 붙일 기준) | `SELECT @@GLOBAL.gtid_executed;` |
| 5 | AWS팀 | EKS backend를 올리고 확인한 뒤 DNS를 AWS로 돌린다(사람이 한다) | `/api/version`이 AWS 사이트 이름 |
| 6 | 양 팀 | 점검 끝. 서비스 확인 | |

```bash
# 1. 활성 → 대기 (Ticket 저장소). 두 git mv 를 한 commit 에 넣는다
git mv k8s/argocd/ticket.yaml k8s/argocd/ticket.disabled.yaml
git mv k8s/argocd/ticket-standby.disabled.yaml k8s/argocd/ticket-standby.yaml
git commit -m "argocd: standby" && git push
```

4의 값이 필요한 이유: RDS에 덤프를 복원한 것 자체가 RDS 자신의 GTID로 binlog에 남는다. Azure가 GTID 자동 위치로 그대로 붙으면 그 복원 트랜잭션을 다시 받으려 한다. 그래서 Azure 쪽 GTID 이력을 "RDS가 쓰기를 열기 직전의 `gtid_executed`"로 맞춘 다음 붙인다(`mysql-replication-start.sh`가 `az mysql flexible-server gtid reset`으로 한다. 이때 Azure MySQL의 기존 백업이 모두 무효가 된다).

### 3.2 자동 전환 다시 켜기

마커 Blob이 남아 있으면 함수는 다음 ALARM을 `ALREADY_COMPLETED`로 무시한다. 복귀가 끝나고 Azure가 다시 복제본이 된 뒤에 지운다.

```bash
# 지우기 전에 내용을 기록으로 남긴다
az storage blob download --auth-mode login --account-name <storage 계정> \
  --container-name failover-state --name failover.json --file failover-$(date -u +%Y%m%d).json
az storage blob delete --auth-mode login --account-name <storage 계정> \
  --container-name failover-state --name failover.json
```

지운 다음 dry-run으로 한 번 시험한다(`functions/README.md`의 "dry-run으로 확인하기"). `STOP_REPLICATION`이 "현재 Source_Host=… IO=Yes SQL=Yes"로, `SWITCH_ARGOCD`가 "aks-standby -> aks"로 나와야 대기 상태가 맞다.

## 4. 확인 명령

```bash
# Azure MySQL: 복제본인가(대기) · 아닌가(활성)
./mysql-replication-status.sh        # 종료 코드 0 = 복제 실행 중, 2 = 복제 없음 · 멈춤

# Argo CD: 경로와 상태
kubectl -n argocd get application root ticketing \
  -o custom-columns=NAME:.metadata.name,PATH:.spec.source.path,SYNC:.status.sync.status,HEALTH:.status.health.status
kubectl -n argocd get application root -o jsonpath='{.spec.syncPolicy.automated}{"\n"}'   # 비어 있으면 자동 동기화가 꺼져 있다

# 워크로드: 활성이면 backend 2/2 · migrate Job 완료, 대기면 backend 0/0 · migrate 없음
kubectl get job,deploy,pod -n ticketing

# 서비스: 활성이면 Azure 사이트 이름(azure-koreacentral)과 로그인 확인
curl -s https://ticket.nyannyanpunch.cloud/api/version

# 복귀 중: 복제 계정 · RDS 접속 여부 · gtid_executed
./mysql-failback-status.sh

# 함수: 전환 기록과 로그
az storage blob download --auth-mode login --account-name <storage 계정> \
  --container-name failover-state --name failover.json --file /dev/stdout
```

| 확인 | 대기 | 활성 |
|---|---|---|
| `mysql-replication-status.sh` | "복제 실행 중"(0) | "복제 설정 없음"(2) |
| `ticketing`의 PATH | `k8s/overlays/aks-standby` | `k8s/overlays/aks` |
| backend | 0/0 | 2/2 |
| `/api/version` (Azure로 직접) | 502 | `azure-koreacentral` |
| 마커 Blob | 없음 | `COMPLETED`(자동 전환일 때) |

## 5. 확인 필요

해 보지 않았거나 문서로 확정하지 못한 것이다. 모의 훈련에서 먼저 본다.

- 자동 전환 함수의 실제 동작 전부(`functions/README.md`의 "확인 필요"). 특히 root 자동 동기화를 끈 뒤 `ticketing` 경로 patch가 유지되는지.
- root 자동 동기화를 `kubectl patch`로 다시 켠 뒤 `bootstrap-argocd`의 `terraform apply`가 차이 없이 지나가는지(Helm 릴리스 값은 바뀌지 않았다).
- 복귀 6번: `mysql.rds_set_external_source_gtid_purged`의 인자 형식, RDS(`gtid_mode = ON`)가 외부 원본의 GTID 복제본으로 깨끗이 붙는지, RDS에서 복제 필터(`mysql.__%`)를 거는 방법. AWS 문서와 AWS팀 확인이 필요하다(`docs/study/dr-flows-study.md` 2.10).
- Microsoft 문서의 data-out 복제는 binlog 파일 · 위치 방식만 설명한다. GTID 자동 위치로 붙는 것은 RDS 쪽 문서 기준이다. 안 되면 파일 · 위치 방식으로 바꾸고, 그때는 덤프를 쓰기가 멈춘 상태에서 떠야 한다.
- `mysqldump --single-transaction --set-gtid-purged=COMMENTED`가 적는 GTID가 스냅샷 시점과 정확히 같은지. 스크립트가 덤프 앞뒤의 `gtid_executed`를 같이 출력하니, 둘이 다를 때는 RDS가 붙은 뒤 중복 키 오류(1062)가 나는지 본다. 확실하게 하려면 3.1의 1번(쓰기 중지) 뒤에 덤프를 뜬다(점검 시간이 덤프 · 복원 시간만큼 길어진다).
- 덤프 안의 `DEFINER`(뷰 · 루틴 · 트리거)가 RDS에 없는 계정이면 복원이 실패한다. 지금 스키마에 그런 객체가 있는지 확인한다.
- 복귀 10번: `az mysql flexible-server gtid reset`에 RDS의 `gtid_executed`(UUID 여러 개)를 그대로 넣을 수 있는지, Azure 자신의 예전 GTID가 들어 있어도 되는지.
- Azure MySQL 관리자 계정이 `performance_schema.processlist`에서 다른 계정의 `Binlog Dump` 스레드를 볼 수 있는지(`mysql-failback-status.sh`).
- 복귀 뒤 `db-init` Job이 만든 계정(`ticketing` · `ticketing_app`)과 Azure 전용 비밀번호는 그대로다(`mysql` 시스템 DB는 덤프 · 복제에 들어가지 않는다). 다음 전환 때 backend가 그대로 접속하는지.
