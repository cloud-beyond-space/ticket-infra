#!/usr/bin/env bash
# 4. HA로 해결되지 않는가? (확인만. 재시작은 사람이 실행)
source "$(dirname "$0")/dr-lib.sh"
section "4. HA 복구 확인 $(now_utc)"

ev="$(aws_q rds describe-events --region "$AWS_REGION" --source-type db-instance \
        --source-identifier "$RDS_ID" --duration 60 --query 'Events[].[Date,Message]' --output text)"
if [ -z "$ev" ]; then result INFO "4.RDS 이벤트" "최근 60분 이벤트 없음 (또는 조회 실패)"
elif printf '%s\n' "$ev" | grep -qi 'failover'; then result INFO "4.RDS 이벤트" "장애조치 이벤트 있음"
  printf '%s\n' "$ev" | grep -i 'failover' | tail -3 | sed 's/^/        /'
else result INFO "4.RDS 이벤트" "장애조치 이벤트 없음"; fi

c="$(http_code "$APP_URL")"
case "$c" in 2*|3*) result OK "4.장애조치·재시작 후" "서비스 복구됨 ($c)" ;;
  *) result FAIL "4.장애조치·재시작 후" "여전히 실패 ($c)" ;; esac

echo "        재시작이 필요하면 직접 실행: kubectl --context $KCTX_AWS -n $APP_NS rollout restart deploy"

if [ "$(count_status '4.장애조치' FAIL)" -ge 1 ]; then result FAIL "4.결론" "HA·재시작으로 해결 안 됨 → DR 판단으로"
else result OK "4.결론" "AWS 안에서 복구됨 → DR 안 함"; fi
