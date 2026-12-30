#!/usr/bin/env bash
# 스크립트 ②: AWS 복귀 점검 (복귀 순서 5 "짧은 점검" 안에서 두 번 실행)
#   --before-promote : Azure 쓰기 차단 → 지연 0 확인 뒤, RDS 쓰기 허용(되돌릴 수 없음) 전
#                      (쓰기 멈춤, 역방향 복제 · GTID, 행 수 · 예매 체크섬, 스키마 · 마이그레이션 버전)
#   --before-switch  : RDS 쓰기 허용 → EKS 앱 복구 뒤, 스위치 ALLOW 전
# 읽기와 테스트 예매만 한다. 스위치·DB·DNS는 바꾸지 않는다.
source "$(dirname "$0")/verify-lib.sh"
source "$V_DIR/../../azure/core/modules/data/scripts/keyvault-access-lib.sh"   # kv_secret: Key Vault 허용 IP 목록에 이 PC의 IP를 넣고 → 읽고 → 뺀다
MODE="${1:-}"
case "$MODE" in --before-promote|--before-switch) ;; *) echo "사용: $0 --before-promote | --before-switch" >&2; exit 2 ;; esac
start_log "failback${MODE#-}"

# Azure 예매 수·최신 ID (쓰기가 멈췄는지 비교용)
az_snapshot() { db_q azure "${SQL_COUNT_LATEST:-SELECT COUNT(*), MAX(id) FROM reservation;}" | tr '\t' ' '; }

{
section "② AWS 복귀 점검 $MODE [전략: $STRATEGY] $(now_utc)"

if [ "$MODE" = "--before-promote" ]; then
# ================= A. Azure 쓰기 멈춤 =================
section "A. Azure 쓰기 멈춤"
switch_check "A1" DENY

ro="$(db_q azure 'SELECT @@read_only;')"
rep="$(kq "$KCTX_AZURE" -n "$APP_NS" get deploy "${BACKEND_DEPLOY:-backend}" -o jsonpath='{.spec.replicas}')"
if [ "$ro" = "1" ] || [ "$rep" = "0" ]; then result OK "A2.Azure 쓰기 차단" "read_only=${ro:-?}, backend replicas=${rep:-?}"
else result FAIL "A2.Azure 쓰기 차단" "read_only=${ro:-?}, backend replicas=${rep:-?} (팀 확인: 차단 방법)"; fi

maint_check "A3.사용자 점검 페이지" "점검 화면"

s1="$(az_snapshot)"; sleep "${STABLE_WAIT_SEC:-60}"; s2="$(az_snapshot)"
if [ -n "$s1" ] && [ "$s1" = "$s2" ]; then result OK "A4.쓰기 멈춤" "${STABLE_WAIT_SEC:-60}초 동안 변화 없음 ($s1)"
else result FAIL "A4.쓰기 멈춤" "${s1:-조회 실패} → ${s2:-조회 실패}"; fi
result INFO "A4.Azure 최종 상태" "$s2"   # --before-switch의 F3에서 다시 비교

# ================= B. 데이터 일치 =================
section "B. 데이터 일치 (RDS = Azure의 복제본)"
if skip_if backup; then
  result INFO "B1.역방향 복제" "SKIP (백업 전략: 덤프로 대신)"
  result INFO "B2.GTID" "SKIP (백업 전략)"
else
  st="$(db_q aws 'SELECT CONCAT(c.SERVICE_STATE, " ", a.SERVICE_STATE, " ", IFNULL(NULLIF(c.LAST_ERROR_MESSAGE, ""), "-")) FROM performance_schema.replication_connection_status c, performance_schema.replication_applier_status a')"
  case "$st" in "ON ON -") result OK "B1.역방향 복제" "IO · SQL ON, 오류 없음" ;;
    *) result FAIL "B1.역방향 복제" "${st:-조회 실패 (rds-toolbox 확인)}" ;; esac

  azg="$(db_q azure 'SELECT @@gtid_executed;' | tr -d '\n')"
  sub="$(db_q aws "SELECT GTID_SUBSET('$azg', @@gtid_executed);")"
  if [ -n "$azg" ] && [ "$sub" = "1" ]; then result OK "B2.GTID" "Azure 거래 전부 RDS에 있음"
  else result FAIL "B2.GTID" "GTID_SUBSET=${sub:-조회 실패}"; fi
fi

for t in ${COMPARE_TABLES:-reservation seat member payment}; do
  a="$(db_q azure "SELECT COUNT(*) FROM $t;")"; r="$(db_q aws "SELECT COUNT(*) FROM $t;")"
  if [ -n "$a" ] && [ "$a" = "$r" ]; then result OK "B3.행 수 $t" "$a"; else result FAIL "B3.행 수 $t" "Azure ${a:-?} / RDS ${r:-?}"; fi
done
a="$(db_q azure "${SQL_LATEST:-SELECT MAX(id), MAX(created_at) FROM reservation;}")"; r="$(db_q aws "${SQL_LATEST:-SELECT MAX(id), MAX(created_at) FROM reservation;}")"
if [ -n "$a" ] && [ "$a" = "$r" ]; then result OK "B3.최신 예매" "$(printf '%s' "$a" | tr '\t' ' ')"
else result FAIL "B3.최신 예매" "Azure ${a:-?} / RDS ${r:-?}"; fi

CK='SELECT CONCAT_WS(" | ", COUNT(*), IFNULL(MAX(id),0), SUM(status="CANCELLED"), BIT_XOR(CRC32(CONCAT_WS("#", id, code, status, IFNULL(cancelled_at, ""))))) FROM reservations'
a="$(db_q azure "$CK")"; r="$(db_q aws "$CK")"
if [ -n "$a" ] && [ "$a" = "$r" ]; then result OK "B4.예매 내용 비교" "같음 (건수 | 최신 id | 취소 | 체크섬 = $a)"
else result FAIL "B4.예매 내용 비교" "Azure ${a:-?} / RDS ${r:-?}"; fi

result INFO "B5.RDS에만 있던 거래" "$(grep -h 'RDS에만\|skip-session' "$V_DIR/../dr-logs/failback-rds.log" 2>/dev/null | tail -2 | cut -f3- | tr '\n' ' ')"

# ================= B6. 스키마 일치 =================
# 복귀 뒤 AWS 앱은 RDS 스키마로 돈다. DR 기간에 Azure에서 마이그레이션이 돌았거나 처음부터 어긋난 테이블이 있으면
# 승격 뒤 앱 오류가 난다. 행 수 · 체크섬(B3 · B4)은 스키마 차이를 못 잡으므로 따로 본다
#   - 테이블 · 컬럼(타입, NULL 허용, 기본값, EXTRA) · 인덱스(이름, 유일성, 컬럼 순서)와 Flyway 마지막 성공 버전
#   - 이름은 소문자로 맞춰 비교한다(RDS lower_case_table_names=0, Azure=1)
#   - RDS의 받이 통(소문자 spring_session*)은 뺀다. RDS의 진짜 세션 테이블은 대문자 SPRING_SESSION* 다
#   - SCHEMA_IGNORE_TABLES="표1 표2" (소문자)로 비교에서 뺄 테이블을 줄 수 있다
section "B6. 스키마 일치"
ign_sql=""; for t in ${SCHEMA_IGNORE_TABLES:-}; do ign_sql="$ign_sql AND LOWER(TABLE_NAME)<>'$t'"; done
rds_ex="AND NOT (BINARY TABLE_NAME LIKE 'spring\\_session%')"
schema_cols() { db_q "$1" "SELECT CONCAT_WS('|', LOWER(TABLE_NAME), LOWER(COLUMN_NAME), COLUMN_TYPE, IS_NULLABLE, IFNULL(COLUMN_DEFAULT, 'NULL'), EXTRA) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() $2 $ign_sql ORDER BY LOWER(TABLE_NAME), ORDINAL_POSITION;"; }
schema_idx()  { db_q "$1" "SELECT CONCAT_WS('|', LOWER(TABLE_NAME), LOWER(INDEX_NAME), NON_UNIQUE, SEQ_IN_INDEX, LOWER(COLUMN_NAME)) FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = DATABASE() $2 $ign_sql ORDER BY 1;"; }
schema_diff() { diff <(printf '%s\n' "$1") <(printf '%s\n' "$2") | grep '^[<>]' | head -3 | sed 's/^</RDS:/; s/^>/Azure:/' | tr '\n' ' '; }
ca="$(schema_cols azure "")"; cr="$(schema_cols aws "$rds_ex")"
ta="$(printf '%s\n' "$ca" | cut -d'|' -f1 | sort -u | grep -c .)"; tr_="$(printf '%s\n' "$cr" | cut -d'|' -f1 | sort -u | grep -c .)"
if [ -z "$ca" ] || [ -z "$cr" ]; then result FAIL "B6.테이블 · 컬럼" "조회 실패 (Azure ${ta}개 / RDS ${tr_}개 테이블)"
elif [ "$ca" = "$cr" ]; then result OK "B6.테이블 · 컬럼" "같음 (테이블 ${ta}개, 컬럼 $(printf '%s\n' "$ca" | grep -c .)개)"
else result FAIL "B6.테이블 · 컬럼" "다름 (Azure ${ta}개 / RDS ${tr_}개 테이블). $(schema_diff "$cr" "$ca")"; fi
ia="$(schema_idx azure "")"; ir="$(schema_idx aws "$rds_ex")"
if [ -z "$ia" ] || [ -z "$ir" ]; then result FAIL "B6.인덱스" "조회 실패"
elif [ "$ia" = "$ir" ]; then result OK "B6.인덱스" "같음 ($(printf '%s\n' "$ia" | cut -d'|' -f1,2 | sort -u | grep -c .)개)"
else result FAIL "B6.인덱스" "다름. $(schema_diff "$ir" "$ia")"; fi
FV="SELECT CONCAT(version, ' ', script) FROM ${FLYWAY_TABLE:-flyway_schema_history} WHERE success = 1 ORDER BY installed_rank DESC LIMIT 1;"
fa="$(db_q azure "$FV")"; fr="$(db_q aws "$FV")"
if [ -z "$fa" ] && [ -z "$fr" ]; then result INFO "B6.마이그레이션 버전" "Flyway 이력 없음 (확인 생략)"
elif [ "$fa" = "$fr" ]; then result OK "B6.마이그레이션 버전" "같음 ($fa)"
else result FAIL "B6.마이그레이션 버전" "Azure ${fa:-없음} / RDS ${fr:-없음} (DR 기간에 Azure에서 마이그레이션이 돌았는지 확인)"; fi

verdict "RDS 쓰기 허용 전" "RDS 쓰기 허용(되돌릴 수 없음)"

else
# ================= C. AWS DB =================
section "C. AWS DB"
ro="$(db_q aws 'SELECT @@read_only;')"
case "$ro" in 0) result OK "C1.쓰기 가능" "read_only=0" ;; *) result FAIL "C1.쓰기 가능" "read_only=${ro:-조회 실패}" ;; esac
rs="$(db_q aws 'SHOW REPLICA STATUS;')"; rc=$?
if [ $rc -eq 0 ] && [ -z "$rs" ]; then result OK "C2.복제 해제" "Empty set"
else result FAIL "C2.복제 해제" "복제 설정 남음 또는 조회 실패"; fi
w="$(db_q aws "INSERT INTO dr_probe.heartbeat(ts, site) VALUES (UTC_TIMESTAMP(3), 'verify'); DELETE FROM dr_probe.heartbeat WHERE site='verify'; SELECT 'done';")"
[ "$w" = "done" ] && result OK "C3.실제 쓰기" "INSERT·DELETE 성공" || result FAIL "C3.실제 쓰기" "실패"
ha="$(aws_q rds describe-db-instances --region "$AWS_REGION" --db-instance-identifier "${RDS_ID:-x}" \
       --query 'DBInstances[0].[DBInstanceStatus,MultiAZ]' --output text | tr '\t' ' ')"
case "$ha" in "available True") result OK "C4.HA" "$ha" ;; *) result FAIL "C4.HA" "${ha:-조회 실패}" ;; esac

# ================= D. AWS 인프라 =================
section "D. AWS 인프라"
endpoints_check "D1.Service" "$KCTX_AWS"
for tg in ${ALB_TG_ARNS:-x}; do
  th="$(aws_q elbv2 describe-target-health --region "$AWS_REGION" --target-group-arn "$tg" \
         --query 'TargetHealthDescriptions[].TargetHealth.State' --output text | tr '\t' '\n' | grep .)"
  if [ -n "$th" ] && ! printf '%s\n' "$th" | grep -qv '^healthy$'; then result OK "D2.ALB ${tg##*/}" "모두 healthy"
  else result FAIL "D2.ALB ${tg##*/}" "$(printf '%s' "${th:-조회 실패}" | tr '\n' ' ')"; fi
done
c="$(http_code "$AWS_TEST_URL$HEALTH_PATH" ${TEST_CURL_ARGS:-})"
[ "$c" = "200" ] && result OK "D3.AWS 원본" "200" || result FAIL "D3.AWS 원본" "$c (팀 확인: 점검 중 시험 경로)"

nodes="$(kq "$KCTX_AWS" get nodes -L topology.kubernetes.io/zone --no-headers)"
nr="$(printf '%s\n' "$nodes" | awk '$2=="Ready"' | grep -c .)"; nz="$(printf '%s\n' "$nodes" | awk '$2=="Ready"{print $NF}' | sort -u | grep -c .)"
[ "$nz" -ge 2 ] && result OK "D4.노드" "Ready $nr, AZ ${nz}곳" || result FAIL "D4.노드" "Ready ${nr:-0}, AZ ${nz:-0}곳"
for sel in ${APP_POD_SELECTORS:-app=backend app=frontend}; do zone_spread "D4.AZ 분산" "$KCTX_AWS" "$sel"; done
hpa="$(kq "$KCTX_AWS" -n "$APP_NS" get hpa --no-headers)"
if [ -z "$hpa" ]; then result INFO "D5.자동 확장" "HPA 없음"
elif printf '%s' "$hpa" | grep -q '<unknown>'; then result FAIL "D5.자동 확장" "<unknown>"; else result OK "D5.자동 확장" "지표 수집됨"; fi

ia="$(kq "$KCTX_AZURE" -n "$APP_NS" get deploy "${BACKEND_DEPLOY:-backend}" -o jsonpath='{..image}')"
ie="$(kq "$KCTX_AWS" -n "$APP_NS" get deploy "${BACKEND_DEPLOY:-backend}" -o jsonpath='{..image}')"
ta="${ia##*:}"; te="${ie##*:}"
# 태그 이름이 달라도(예: AKS 3.0, EKS 7eb2752) ACR 안에서 같은 이미지(다이제스트)면 같은 버전으로 본다
same=""
if [ -n "$te" ] && [ -n "$ta" ] && [ "$ta" != "$te" ]; then
  acr="${ia%%.*}"; repo="${ia#*/}"; repo="${repo%%:*}"
  dg="$(az_q acr repository show-tags -n "$acr" --repository "$repo" --detail --query "[?name=='$ta'].digest | [0]" -o tsv)"
  tags="$(az_q acr repository show-tags -n "$acr" --repository "$repo" --detail --query "[?digest=='$dg'].name" -o tsv)"
  printf '%s\n' "$tags" | grep -qx "$te" && same=1
fi
if [ -n "$te" ] && { [ "$ta" = "$te" ] || [ -n "$same" ]; }; then result OK "D6.배포 버전" "EKS $te = AKS $ta"
else result FAIL "D6.배포 버전" "EKS ${te:-?} / AKS ${ta:-?} (ACR에서 같은 이미지 아님)"; fi
if ! kq "$KCTX_AWS" get ns argocd >/dev/null; then result SKIP "D6.Argo CD" "EKS에 Argo CD 없음"
else for a in ${ARGO_APPS_AWS:-ticketing}; do
  sh="$(kq "$KCTX_AWS" -n argocd get applications.argoproj.io "$a" -o jsonpath='{.status.sync.status} {.status.health.status}')"
  [ "$sh" = "Synced Healthy" ] && result OK "D6.Argo CD $a" "$sh" || result FAIL "D6.Argo CD $a" "${sh:-조회 실패}"
done; fi

pods="$(kq "$KCTX_AWS" -n "$DIAG_NS" get pods -l "$DIAG_LABEL" --field-selector=status.phase=Running \
         -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.nodeName}{"\n"}{end}')"
if [ -z "$pods" ]; then result FAIL "D7.원인 기능" "EKS 진단 파드 없음"
else
  printf '%s\n' "$pods" | while read -r pod node; do
    [ -z "$pod" ] && continue
    z="$(kq "$KCTX_AWS" get node "$node" -o jsonpath='{.metadata.labels.topology\.kubernetes\.io/zone}')"
    fail=0; for _ in $(seq 1 "${DNS_TRIES:-5}"); do
      kq "$KCTX_AWS" -n "$DIAG_NS" exec "$pod" -- dig +short +time=1 +tries=1 @"${VPC_DNS:-10.0.0.2}" "${RDS_HOST:-x}" | grep -q . || fail=$((fail+1)); done
    [ "$fail" -eq 0 ] && result OK "D7.VPC DNS $z" "${DNS_TRIES:-5}회 성공" || result FAIL "D7.VPC DNS $z" "${fail}회 실패"
    if kq "$KCTX_AWS" -n "$DIAG_NS" exec "$pod" -- nc -z -w 3 "${RDS_HOST:-x}" 3306 >/dev/null; then result OK "D7.RDS 연결 $z" "3306 연결"
    else result FAIL "D7.RDS 연결 $z" "연결 실패"; fi
  done
fi

sm="$(aws_q secretsmanager describe-secret --region "$AWS_REGION" --secret-id "${SECRET_ID:-x}" --query LastChangedDate --output text)"
kv="$(kv_secret show --vault-name "${AZ_KEYVAULT:-x}" -n "${KV_SECRET_NAME:-x}" --query attributes.updated -o tsv 2>/dev/null)"
cmp="$(python3 -c "
import sys
from datetime import datetime,timezone
def p(s):
    s=s.strip().replace('Z','+00:00')
    d=datetime.fromisoformat(s); return d if d.tzinfo else d.replace(tzinfo=timezone.utc)
try: print('OK' if p(sys.argv[1])>=p(sys.argv[2]) else 'OLD')
except Exception: print('')" "$sm" "$kv")"
case "$cmp" in OK) result OK "D8.Secrets Manager" "Key Vault보다 같거나 최신" ;; OLD) result FAIL "D8.Secrets Manager" "Key Vault보다 오래됨 ($sm < $kv)" ;;
  *) result FAIL "D8.Secrets Manager" "조회 실패" ;; esac

dp="$(diag_pod "$KCTX_AWS")"
if [ -n "$dp" ] && kq "$KCTX_AWS" -n "$DIAG_NS" exec "$dp" -- nc -z -w 3 "${AWS_REDIS_HOST:-x}" "${AWS_REDIS_PORT:-6379}" >/dev/null; then
  result OK "D9.ElastiCache" "연결됨"; else result FAIL "D9.ElastiCache" "연결 실패"; fi

nacl="$(nacl_deny_cidrs 'PortRange.From==`3306` || PortRange.From==`80` || PortRange.From==`443`')"
aws_q ec2 describe-vpcs --region "$AWS_REGION" --max-items 1 >/dev/null; rc=$?
if [ $rc -eq 0 ] && [ -z "$nacl" ]; then result OK "D10.NACL" "주입·차단 규칙 해제됨"
else result FAIL "D10.NACL" "남은 규칙: ${nacl:-조회 실패}"; fi

ev="$(aws_q logs filter-log-events --region "$AWS_REGION" --log-group-name "${CW_APP_LOG_GROUP:-x}" \
       --start-time "$(ms_ago "${LOG_WINDOW_MIN:-10}")" --limit 1 --query 'length(events)' --output text)"
[ "${ev:-0}" -ge 1 ] 2>/dev/null && result OK "D11.감시" "최근 ${LOG_WINDOW_MIN:-10}분 로그 있음" || result FAIL "D11.감시" "로그 없음"

# ================= E. 서비스 =================
section "E. 서비스 — AWS 원본 주소 $AWS_TEST_URL (사용자 경로와 분리)"
if [ -n "${SAMPLE_IDS_FILE:-}" ] && [ -s "$SAMPLE_IDS_FILE" ]; then
  miss=0; total=0
  while read -r id; do [ -z "$id" ] && continue; total=$((total+1))
    c="$(http_code "$AWS_TEST_URL${GET_BOOKING_PREFIX:-/api/reservations/}$id" ${TEST_CURL_ARGS:-} -H "Authorization: Bearer ${ADMIN_TOKEN:-}")"
    [ "$c" = "200" ] || miss=$((miss+1)); done < "$SAMPLE_IDS_FILE"
  [ "$miss" -eq 0 ] && result OK "E2.DR 기간 예매 표본" "${total}건 모두 조회" || result FAIL "E2.DR 기간 예매 표본" "${total}건 중 ${miss}건 없음 → 데이터 누락"
else result INFO "E2.DR 기간 예매 표본" "SKIP (예매 전체는 --before-promote B4 체크섬으로 비교)"; fi
# shellcheck disable=SC2086
smoke_flow "E" "$AWS_TEST_URL" aws ${TEST_CURL_ARGS:-}
# shellcheck disable=SC2086
p95_check "E4" "$AWS_TEST_URL${P95_PATH:-$HEALTH_PATH}" ${TEST_CURL_ARGS:-}

# ================= F. 사용자를 돌려받을 준비 =================
section "F. 사용자를 돌려받을 준비"
switch_check "F1" DENY
maint_check "F2.사용자 점검 페이지" "아직 점검 화면 (Azure 헬스 체크를 켰다면 사용자가 AWS 앱에 들어오는지 확인)"
s="$(az_snapshot)"
if [ -n "${AZ_FINAL_STATE:-}" ] && [ "$s" = "$AZ_FINAL_STATE" ]; then result OK "F3.Azure 쓰기 0 유지" "$s"
elif [ -z "${AZ_FINAL_STATE:-}" ]; then result PENDING "F3.Azure 쓰기 0 유지" "AZ_FINAL_STATE 미입력 (--before-promote A4의 값). 현재 $s"
else result FAIL "F3.Azure 쓰기 0 유지" "$AZ_FINAL_STATE → $s"; fi

verdict "스위치 ALLOW 전" "스위치 ALLOW"
fi
} 2>&1 | tee "$LOG_FILE"
