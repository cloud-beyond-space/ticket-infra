#!/usr/bin/env bash
# 0. 사전 점검: 훈련(또는 평소)에 DR이 가능한 상태인지. STRATEGY에 따라 확인 항목이 다르다.
source "$(dirname "$0")/dr-lib.sh"
section "0. 사전 점검 [전략: $STRATEGY] $(now_utc)"

p="$(hc_healthy_pct "$R53_HC_AWS")"
if [ "$p" -lt 0 ]; then result FAIL "0.Route53 AWS" "조회 실패"
elif [ "$p" -gt 50 ]; then result OK "0.Route53 AWS" "정상 ${p}%"
else result FAIL "0.Route53 AWS" "비정상 (정상 ${p}%)"; fi

if [ -z "${R53_HC_AZURE:-}" ]; then result SKIP "0.Route53 Azure" "Azure 상태 확인 없음 (dr_azure_health_check 꺼짐)"; p=0
else p="$(hc_healthy_pct "$R53_HC_AZURE")"; fi
if [ -z "${R53_HC_AZURE:-}" ]; then :
elif [ "$p" -lt 0 ]; then result FAIL "0.Route53 Azure" "조회 실패"
elif [ "$p" -le 50 ]; then result OK "0.Route53 Azure" "비정상 = 대기 중 (정상 ${p}%)"
else result WARN "0.Route53 Azure" "정상 ${p}% → 승격된 상태? 이중 쓰기 확인 필요"; fi

if [ "$STRATEGY" = "backup" ]; then
  # 백업: 복제 · heartbeat · VPN 대신 덤프 나이만 본다
  result SKIP "0.복제 상태" "백업 전략 (복제 없음)"
  result SKIP "0.heartbeat" "백업 전략 (Azure MySQL 없음)"
  result SKIP "0.VPN" "백업 전략 (복제 경로 불필요)"
  d="$(cw_latest LastDumpAgeMinutes 30)"; src=""
  # 감시 작업 지표가 없으면 평소 백업 CronJob 의 마지막 성공 시각으로 직접 조회 (웜의 복제 직접 조회와 같은 방식, 기준은 같다)
  [ -n "$d" ] || { d="$(bash "$(dirname "$0")/../backup-strategy/backup-strategy.sh" dump-age 2>/dev/null || true)"; [ -n "$d" ] && src=" (직접 조회)" && DIRECT_DUMP=1; }
  if [ -z "$d" ]; then result FAIL "0.백업 덤프" "덤프 지표 없음, 직접 조회도 실패 (rds-dump CronJob · 컨텍스트 확인)"
  elif le "$d" "${MAX_DUMP_AGE:-30}"; then result OK "0.백업 덤프" "마지막 덤프 ${d}분 전${src}"
  else result FAIL "0.백업 덤프" "마지막 덤프 ${d}분 전 (기준 ${MAX_DUMP_AGE:-30}분)"; fi
else
  # 웜 · 파일럿: 복제가 살아 있어야 한다
  r="$(cw_latest ReplicaRunning)"; l="$(cw_latest ReplicationLagSeconds)"
  DIRECT_REPL=""
  if [ -z "$r" ]; then
    # 감시 작업 지표가 없으면 mysql-toolbox 파드로 직접 조회
    d="$(azure_replica_direct)"
    io="$(echo "$d" | sed -n 's/^Replica_IO_Running=//p')"
    sq="$(echo "$d" | sed -n 's/^Replica_SQL_Running=//p')"
    l="$(echo "$d" | sed -n 's/^Seconds_Behind_Source=//p')"
    if [ -z "$d" ]; then result FAIL "0.복제 상태" "지표 없음, 직접 조회도 실패 (복제 미설정 · 컨텍스트 · toolbox 파드 확인)"
    elif [ "$io" != "Yes" ] || [ "$sq" != "Yes" ]; then result FAIL "0.복제 상태" "복제 멈춤 (직접 조회: IO $io, SQL $sq)"
    elif [ -n "$l" ] && [ "$l" != "NULL" ] && le "$l" "${MAX_REPL_LAG:-30}"; then DIRECT_REPL=1; result OK "0.복제 상태" "정상, 지연 ${l}초 (직접 조회)"
    else DIRECT_REPL=1; result WARN "0.복제 상태" "지연 ${l:-?}초 (직접 조회)"; fi
  elif [ "$r" != "1.0" ]; then result FAIL "0.복제 상태" "복제 멈춤"
  elif [ -n "$l" ] && le "$l" "${MAX_REPL_LAG:-30}"; then result OK "0.복제 상태" "정상, 지연 ${l}초"
  else result WARN "0.복제 상태" "지연 ${l:-?}초"; fi

  h="$(cw_latest HeartbeatAgeSeconds)"
  if [ -z "$h" ]; then result WARN "0.heartbeat" "지표 없음"
  elif le "$h" "${MAX_HEARTBEAT_AGE:-60}"; then result OK "0.heartbeat" "${h}초 전 기록까지 Azure에 있음"
  else result WARN "0.heartbeat" "${h}초 전 기록이 마지막"; fi

  up="$(aws_q ec2 describe-vpn-connections --region "$AWS_REGION" --query 'VpnConnections[].VgwTelemetry[].Status' --output text | tr '\t' '\n' | grep -c '^UP')"
  if [ "${up:-0}" -ge 1 ]; then result OK "0.VPN" "터널 UP ${up}개"; else result FAIL "0.VPN" "UP 터널 없음"; fi
fi

# 평소 Azure 상태가 전략과 맞는지 (웜만 AKS가 떠 있어야 한다)
if [ "$STRATEGY" = "warm" ]; then
  n="$(kq "$KCTX_AZURE" get nodes --no-headers | awk '$2=="Ready"' | grep -c .)"
  if [ "${n:-0}" -ge 1 ]; then result OK "0.AKS" "노드 Ready $n (웜 최소 구성)"; else result FAIL "0.AKS" "Ready 노드 없음 (웜은 떠 있어야 함)"; fi
else
  result SKIP "0.AKS" "$STRATEGY 전략 (평소 삭제 상태, 전환 때 생성)"
fi

s="$(http_body "$SWITCH_URL" | tr -d '[:space:]')"
if [ "$s" = "ALLOW" ]; then result OK "0.스위치" "ALLOW"; else result FAIL "0.스위치" "${s:-읽기 실패}"; fi

m="$(cw_latest MonitorHeartbeat)"
if [ -n "$m" ]; then result OK "0.감시 작업" "동작 중"
elif [ -n "${DIRECT_REPL:-}" ]; then result WARN "0.감시 작업" "지표 없음 (미배포). 복제는 직접 조회로 확인함"
elif [ -n "${DIRECT_DUMP:-}" ]; then result WARN "0.감시 작업" "지표 없음 (미배포). 백업 덤프는 직접 조회로 확인함"
else result FAIL "0.감시 작업" "최근 5분 지표 없음"; fi

if [ "${DECLARE_WAIT_MIN:-5}" != "0" ]; then
  result INFO "0.선언 대기 N" "${DECLARE_WAIT_MIN:-5}분 (전략 실험 중이면 0으로 두고 바로 선언)"
fi

if [ "$(count_status 0. FAIL)" -eq 0 ]; then result OK "0.결론" "훈련 시작 가능 [$STRATEGY]"
else result FAIL "0.결론" "FAIL 항목을 고친 뒤 다시 점검"; fi
