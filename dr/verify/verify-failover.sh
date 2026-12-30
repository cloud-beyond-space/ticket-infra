#!/usr/bin/env bash
# 스크립트 ①: Azure 전환 점검
# 언제: 전환 순서 5(DB 승격, T4) 뒤, 7(Route 53 전환, T5) 전. 1차 스모크를 포함한다.
# 하는 일: 읽기와 테스트 예매만 한다. 스위치·DNS는 바꾸지 않는다.
source "$(dirname "$0")/verify-lib.sh"
start_log failover

{
section "① Azure 전환 점검 [전략: $STRATEGY] $(now_utc)"

# ---------------- A. 반대쪽(AWS) 차단 ----------------
section "A. AWS 차단"
switch_check "A1" DENY

# A2. EKS 앱·프로브 0 (전환 순서 1)
for d in ${AWS_FENCE_DEPLOYS:-backend frontend dr-probe}; do
  out="$(kq "$KCTX_AWS" -n "$APP_NS" get deploy "$d" -o jsonpath='{.spec.replicas}/{.status.readyReplicas}')"
  rc=$?
  if [ $rc -ne 0 ] || [ -z "$out" ]; then result PENDING "A2.EKS $d" "EKS API 무응답 (AWS 복구 시 0인지 먼저 확인)"
  elif [ "${out%%/*}" = "0" ]; then result OK "A2.EKS $d" "replicas 0"
  else result FAIL "A2.EKS $d" "replicas $out (0이어야 함)"; fi
done

# A3. ALB 점검 규칙 (failover.sh 2단계 펜싱이 넣는다. dr/maintenance/alb.sh 의 is_on 과 같은 기준)
# AWS 로 잘못 온 사용자를 점검 화면으로 돌려보내는 규칙이다. DB NACL 은 보지 않는다: 훈련의 장애 주입 규칙일 뿐 펜싱이 아니다
if host="$(kq "$KCTX_AWS" -n "$APP_NS" get ingress "${DR_INGRESS:-ticketing}" -o jsonpath='{.spec.rules[0].host}')"; then
  if [ -n "$host" ] && [ "$host" = "${SERVICE_DOMAIN:-}" ]; then result OK "A3.ALB 점검 규칙" "켜짐 ($host → 점검 화면 503)"
  else result FAIL "A3.ALB 점검 규칙" "꺼져 있음 → NO_WAIT=1 ./dr/maintenance/alb.sh on"; fi
else result PENDING "A3.ALB 점검 규칙" "Ingress 조회 실패 (EKS 무응답이면 AWS 복구 시 alb.sh on 을 먼저)"; fi

# ---------------- B. Azure DB ----------------
section "B. Azure DB"
ro="$(db_q azure 'SELECT @@read_only;')"
case "$ro" in 0) result OK "B1.쓰기 가능" "read_only=0" ;; 1) result FAIL "B1.쓰기 가능" "read_only=1 (승격 안 됨)" ;;
  *) result FAIL "B1.쓰기 가능" "조회 실패" ;; esac

if skip_if backup; then result INFO "B2.복제 해제" "SKIP (백업 전략: 덤프 복원, 복제 없음)"
else
  rs="$(db_q azure 'SHOW REPLICA STATUS;')"; rc=$?
  if [ $rc -ne 0 ]; then result FAIL "B2.복제 해제" "조회 실패"
  elif [ -z "$rs" ]; then result OK "B2.복제 해제" "Empty set"
  else result FAIL "B2.복제 해제" "아직 복제 설정이 남아 있음"; fi
fi

w="$(db_q azure "INSERT INTO dr_probe.heartbeat(ts, site) VALUES (UTC_TIMESTAMP(3), 'verify'); DELETE FROM dr_probe.heartbeat WHERE site='verify'; SELECT 'done';")"
if [ "$w" = "done" ]; then result OK "B3.실제 쓰기" "INSERT·DELETE 성공"
else result FAIL "B3.실제 쓰기" "실패 (read-only 또는 테스트 테이블 없음)"; fi

mc="$(db_q azure "SELECT @@max_connections;")"; tc="$(db_q azure "SHOW STATUS LIKE 'Threads_connected';" | awk '{print $2}')"
pods="$(kq "$KCTX_AZURE" -n "$APP_NS" get deploy "${BACKEND_DEPLOY:-backend}" -o jsonpath='{.spec.replicas}')"
need="$(python3 -c "import sys;print(int(int(sys.argv[1] or 0)*int(sys.argv[2])*float(sys.argv[3])))" "${pods:-0}" "${DB_POOL_SIZE:-10}" "${CONN_MARGIN:-1.5}" 2>/dev/null)"
if [ -n "$mc" ] && [ -n "$tc" ] && [ "$mc" -ge "${need:-0}" ] && [ $(( tc * 100 / mc )) -lt "${CONN_USE_MAX_PCT:-80}" ]; then
  result OK "B4.연결 수 여유" "max $mc ≥ 필요 $need, 사용 $tc"
else result FAIL "B4.연결 수 여유" "max ${mc:-?}, 필요 ${need:-?}, 사용 ${tc:-?}"; fi

lb="$(db_q azure "${SQL_LATEST:-SELECT MAX(id), MAX(created_at) FROM reservation;}")"
result INFO "B5.마지막 예매" "${lb:-조회 실패} (RPO 계산용)"

# ---------------- C. Azure 인프라 ----------------
section "C. Azure 인프라"
endpoints_check "C1.Service" "$KCTX_AZURE"

hg="$(az_q network application-gateway show-backend-health -g "${AZ_RG:-x}" -n "${AZ_APPGW:-x}" \
      --query 'backendAddressPools[].backendHttpSettingsCollection[].servers[].health' -o tsv)"
if [ -n "$hg" ] && ! printf '%s\n' "$hg" | grep -qv '^Healthy$'; then result OK "C2.App Gateway" "모든 대상 Healthy ($(printf '%s\n' "$hg" | grep -c .)개)"
else result FAIL "C2.App Gateway" "$(printf '%s' "${hg:-조회 실패}" | tr '\n' ' ')"; fi

# C3(Front Door 오리진)은 뺐다. 입구는 App Gateway 하나이고 C2가 대상 상태를 본다

nodes="$(kq "$KCTX_AZURE" get nodes -l kubernetes.azure.com/mode=user -L topology.kubernetes.io/zone --no-headers)"
nr="$(printf '%s\n' "$nodes" | awk '$2=="Ready"' | grep -c .)"
nz="$(printf '%s\n' "$nodes" | awk '$2=="Ready"{print $NF}' | sort -u | grep -c .)"
if [ "$nr" -ge "${USER_NODES_MIN:-2}" ] && [ "$nz" -ge 2 ]; then result OK "C4.User 풀 노드" "Ready $nr, Zone ${nz}곳"
else result FAIL "C4.User 풀 노드" "Ready ${nr:-0} (기준 ${USER_NODES_MIN:-2}), Zone ${nz:-0}곳 (AKS API 접근 확인)"; fi

for d in ${APP_DEPLOYS:-backend frontend}; do
  out="$(kq "$KCTX_AZURE" -n "$APP_NS" get deploy "$d" -o jsonpath='{.spec.replicas} {.status.readyReplicas}')"
  set -- $out
  if [ -n "${1:-}" ] && [ "${1:-0}" -ge 1 ] && [ "${1:-0}" = "${2:-0}" ]; then result OK "C5.파드 $d" "$2/$1 Ready"
  else result FAIL "C5.파드 $d" "${2:-0}/${1:-?} Ready"; fi
done
for sel in ${APP_POD_SELECTORS:-app=backend app=frontend}; do zone_spread "C5.Zone 분산" "$KCTX_AZURE" "$sel"; done

if kq "$KCTX_AZURE" top nodes >/dev/null; then
  hpa="$(kq "$KCTX_AZURE" -n "$APP_NS" get hpa --no-headers)"
  if [ -z "$hpa" ]; then result INFO "C6.자동 확장" "HPA 없음"
  elif printf '%s' "$hpa" | grep -q '<unknown>'; then result FAIL "C6.자동 확장" "HPA가 사용량을 못 읽음 (<unknown>)"
  else result OK "C6.자동 확장" "지표 수집됨"; fi
else result FAIL "C6.자동 확장" "Metrics API 응답 없음"; fi

for a in ${ARGO_APPS_AZURE:-ticketing}; do
  sh="$(kq "$KCTX_AZURE" -n argocd get applications.argoproj.io "$a" -o jsonpath='{.status.sync.status} {.status.health.status}')"
  if [ "$sh" = "Synced Healthy" ]; then result OK "C7.Argo CD $a" "$sh"
  else result FAIL "C7.Argo CD $a" "${sh:-조회 실패}"; fi
done
img="$(kq "$KCTX_AZURE" -n "$APP_NS" get deploy "${BACKEND_DEPLOY:-backend}" -o jsonpath='{..image}')"
result INFO "C7.이미지" "${img:-조회 실패}"

allp="$(kq "$KCTX_AZURE" -n "$APP_NS" get pods --no-headers)"
bad="$(printf '%s\n' "$allp" | grep -E 'ImagePull|ErrImage')"
if [ -z "$allp" ]; then result FAIL "C8.이미지 받기" "파드 조회 실패"
elif [ -z "$bad" ]; then result OK "C8.이미지 받기" "ImagePull 오류 없음"
else result FAIL "C8.이미지 받기" "$(printf '%s' "$bad" | awk '{print $1}' | tr '\n' ' ')"; fi

dp="$(diag_pod "$KCTX_AZURE")"
if [ -z "$dp" ]; then result FAIL "C9.Key Vault" "AKS 진단 파드 없음"; result FAIL "C10.Redis" "AKS 진단 파드 없음"
else
  kvip="$(kq "$KCTX_AZURE" -n "$DIAG_NS" exec "$dp" -- dig +short "${AZ_KEYVAULT:-x}.vault.azure.net" | grep -E '^[0-9]' | tail -1)"
  case "$kvip" in ${PE_PREFIX:-172.16.30.}*) result OK "C9.Key Vault" "$kvip (Private Endpoint)" ;;
    "") result FAIL "C9.Key Vault" "이름을 못 풂" ;; *) result FAIL "C9.Key Vault" "$kvip (사설 IP 아님)" ;; esac
  if kq "$KCTX_AZURE" -n "$DIAG_NS" exec "$dp" -- nc -z -w 3 "${AZ_REDIS_HOST:-x}" "${AZ_REDIS_PORT:-10000}" >/dev/null; then
    result OK "C10.Redis" "${AZ_REDIS_HOST:-?}:${AZ_REDIS_PORT:-10000} 연결됨"
  else result FAIL "C10.Redis" "연결 실패"; fi
fi

la=""
case "${AZ_LA_WORKSPACE_ID:-}" in ""|"<"*) ;;   # 작업 영역 ID 가 없으면 조회하지 않는다(az 확장 설치 질문에서 멈춘 적 있음)
  *) la="$(az_q monitor log-analytics query -w "${AZ_LA_WORKSPACE_ID:-x}" \
      --analytics-query "ContainerLogV2 | where TimeGenerated > ago(${LOG_WINDOW_MIN:-10}m) and PodNamespace == '$APP_NS' | count" \
      --query '[0].Count' -o tsv </dev/null)" ;;
esac
if [ -z "${AZ_LA_WORKSPACE_ID:-}" ] || [ "${AZ_LA_WORKSPACE_ID#<}" != "$AZ_LA_WORKSPACE_ID" ]; then result SKIP "C11.감시" "AZ_LA_WORKSPACE_ID 없음"
elif [ -n "$la" ] && [ "$la" -ge 1 ] 2>/dev/null; then result OK "C11.감시" "최근 ${LOG_WINDOW_MIN:-10}분 로그 ${la}건"
else result FAIL "C11.감시" "로그 ${la:-조회 실패}"; fi

# ---------------- D. 서비스 (1차 스모크) ----------------
section "D. 서비스 — App Gateway 직접 (1차 스모크, ${AZURE_RESOLVE:-AZURE_RESOLVE 없음})"
# shellcheck disable=SC2086
smoke_flow "D" "$AZ_ENTRY_URL" azure $AZ_CURL_ARGS
# shellcheck disable=SC2086
p95_check "D7" "$AZ_ENTRY_URL${P95_PATH:-$HEALTH_PATH}" $AZ_CURL_ARGS
if [ -n "${OFF_FEATURE_CHECK_CMD:-}" ]; then
  if sh -c "$OFF_FEATURE_CHECK_CMD" >/dev/null 2>&1; then result OK "D8.끌 기능" "꺼짐"; else result FAIL "D8.끌 기능" "켜짐"; fi
else result PENDING "D8.끌 기능" "팀 확인: 최소 서비스에서 끌 기능 미정"; fi

# ---------------- E. 사용자를 받을 준비 ----------------
section "E. 사용자를 받을 준비"
appgw_ip="${AZURE_RESOLVE##*:}"
cert="$(echo | openssl s_client -connect "${appgw_ip:-x}:443" -servername "${SERVICE_DOMAIN:-x}" 2>/dev/null)"
if [ -z "$cert" ]; then result FAIL "E1.도메인 인증서" "가져오지 못함"
else
  # macOS 기본 openssl(LibreSSL)은 -ext 가 없다. -text 의 SAN 줄로 본다
  san="$(printf '%s' "$cert" | openssl x509 -noout -text 2>/dev/null | grep -A1 'Subject Alternative Name')"
  if printf '%s' "$san" | grep -q -e "DNS:${SERVICE_DOMAIN:-x}" -e "DNS:\*\.${SERVICE_DOMAIN#*.}" && printf '%s' "$cert" | openssl x509 -noout -checkend $(( ${CERT_MIN_DAYS:-7} * 86400 )) >/dev/null 2>&1; then
    result OK "E1.도메인 인증서" "${SERVICE_DOMAIN}, ${CERT_MIN_DAYS:-7}일 이상 남음"
  else result FAIL "E1.도메인 인증서" "이름 불일치 또는 만료 임박"; fi
fi

# E2(Front Door 사용자 지정 도메인)는 뺐다. App Gateway 인증서는 E1이 본다

if [ -n "${HC_AZURE:-}" ]; then az_pct="$(hc_success_pct "$HC_AZURE")%"; else az_pct="꺼짐(AWS 실패 약 90초 뒤 이미 넘어가 있음)"; fi
dns="$( (dig +short "${SERVICE_DOMAIN:-x}" @8.8.8.8 2>/dev/null || nslookup "${SERVICE_DOMAIN:-x}" 8.8.8.8 2>/dev/null) | tr '\n' ' ')"
result INFO "E3.Route 53 상태" "Azure HC ${az_pct}, DNS: ${dns:-조회 실패} (팀 확인: Azure 쪽 스위치가 없어 Azure HC가 정상이 되면 자동 전환됨)"

verdict "Azure 전환" "Route 53 전환 진행"
} 2>&1 | tee "$LOG_FILE"
