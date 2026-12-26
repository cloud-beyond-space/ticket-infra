#!/usr/bin/env bash
# 5. Azure로 넘어갈 수 있는가? STRATEGY에 따라 확인 항목이 다르다.
source "$(dirname "$0")/dr-lib.sh"
section "5. Azure 준비 확인 [전략: $STRATEGY] $(now_utc)"

c="$(http_code_azure "$AZURE_READY_URL")"
# 선언 전에는 Azure 앱이 0이라 502가 정상이다. 입구(App Gateway)가 응답하는지만 본다
case "$c" in
  000) result FAIL "5.Azure 입구" "App Gateway 응답 없음" ;;
  2*|3*) result OK "5.Azure 입구" "App Gateway $c (앱 응답)" ;;
  *) result OK "5.Azure 입구" "App Gateway $c (입구는 살아 있음, 앱은 승격 뒤에 올린다)" ;;
esac

if [ "$STRATEGY" = "warm" ]; then
  nodes="$(kq "$KCTX_AZURE" get nodes --no-headers)"
  nr="$(printf '%s\n' "$nodes" | awk '$2=="Ready"' | grep -c .)"
  pr="$(kq "$KCTX_AZURE" -n "${APP_NS_AZURE:-default}" get pods --no-headers | awk '$3=="Running"' | grep -c .)"
  if [ "${nr:-0}" -ge 1 ]; then result OK "5.AKS" "노드 Ready $nr, 실행 중 파드 $pr"; else result FAIL "5.AKS" "Ready 노드 없음"; fi
else
  result SKIP "5.AKS" "$STRATEGY 전략 (전환 때 생성)"
fi

if [ "$STRATEGY" = "backup" ]; then
  result SKIP "5.Azure MySQL" "백업 전략 (전환 때 생성 후 덤프 복원)"
  result SKIP "5.복제" "백업 전략 (복제 없음)"
  d="$(cw_latest LastDumpAgeMinutes 60)"; src=""
  [ -n "$d" ] || { d="$(bash "$(dirname "$0")/../backup-strategy/backup-strategy.sh" dump-age 2>/dev/null || true)"; [ -n "$d" ] && src=" (직접 조회)"; }
  if [ -z "$d" ]; then result FAIL "5.백업 덤프" "덤프 지표 없음, 직접 조회도 실패 → 복원할 덤프 확인"
  else result OK "5.백업 덤프" "마지막 덤프 ${d}분 전${src} (RPO ≈ 이 시간 + 경과)"; fi
else
  st="$(az mysql flexible-server show -g "$AZURE_RG" -n "$AZURE_MYSQL_NAME" --query state -o tsv 2>/dev/null)"
  case "$st" in Ready) result OK "5.Azure MySQL" "Ready" ;; "") result FAIL "5.Azure MySQL" "조회 실패" ;; *) result FAIL "5.Azure MySQL" "$st" ;; esac

  r="$(cw_latest ReplicaRunning)"; l="$(cw_latest ReplicationLagSeconds)"
  if [ "$r" = "1.0" ]; then result OK "5.복제" "정상, 지연 ${l:-?}초"
  elif [ -z "$r" ]; then result WARN "5.복제" "지표 없음"
  else result WARN "5.복제" "멈춤 (복제 경로 차단이면 받은 데이터까지는 승격 가능)"; fi

  h="$(cw_latest HeartbeatAgeSeconds 10)"
  if [ -n "$h" ]; then
    last="$(python3 -c "import datetime,sys;print((datetime.datetime.utcnow()-datetime.timedelta(seconds=float(sys.argv[1]))).strftime('%Y-%m-%dT%H:%M:%SZ'))" "$h")"
    result INFO "5.마지막 쓰기 시각" "$last (RPO 계산용 기록)"
  fi
fi

echo "        Azure 지역 상태는 직접 확인: https://azure.status.microsoft (Korea Central)"
if [ "$(count_status 5. FAIL)" -eq 0 ]; then result OK "5.결론" "선언 가능 [$STRATEGY]"
else result FAIL "5.결론" "선언 보류 (FAIL 항목 해결 필요)"; fi
