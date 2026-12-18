#!/usr/bin/env bash
# 1. 진짜 사용자 장애인가? (서울 밖 두 곳에서 동시에 실패 + 예매 불가)
source "$(dirname "$0")/dr-lib.sh"
section "1. 사용자 장애 확인 $(now_utc)"

p="$(hc_healthy_pct "$R53_HC_AWS")"
if [ "$p" -lt 0 ]; then result WARN "1.Route53 AWS" "조회 실패"
elif [ "$p" -le 18 ]; then result FAIL "1.Route53 AWS" "검사 지점 대부분 실패 (정상 ${p}%)"
else result OK "1.Route53 AWS" "정상 ${p}%"; fi

c="$(http_code "$APP_URL")"
case "$c" in 2*|3*) result OK "1.외부 직접 호출" "$c" ;; *) result FAIL "1.외부 직접 호출" "$c (5xx 또는 000=연결 불가)" ;; esac

a="$(cw_latest AwsAppUp)"
if [ -z "$a" ]; then result WARN "1.Azure 쪽 감시" "지표 없음"
elif [ "$a" = "0.0" ]; then result FAIL "1.Azure 쪽 감시" "Azure에서 본 AWS 응답 실패"
else result OK "1.Azure 쪽 감시" "Azure에서 본 AWS 정상"; fi

if [ -n "${TEST_BOOKING_CMD:-}" ]; then
  if sh -c "$TEST_BOOKING_CMD" >/dev/null 2>&1; then result OK "1.테스트 예매" "성공"
  else result FAIL "1.테스트 예매" "실패"; fi
else
  result SKIP "1.테스트 예매" "TEST_BOOKING_CMD 미설정 (브라우저로 직접 확인)"
fi

r53="$(count_status 1.Route53 FAIL)"; ext="$(count_status 1.외부 FAIL)"; az="$(count_status 1.Azure FAIL)"
if [ "$r53" -ge 1 ] && { [ "$ext" -ge 1 ] || [ "$az" -ge 1 ]; }; then
  result FAIL "1.결론" "실제 사용자 장애 (서울 밖 여러 곳에서 실패)"
elif [ "$ext" -ge 1 ] || [ "$az" -ge 1 ]; then
  result WARN "1.결론" "일부만 실패 → 1분 뒤 다시 확인"
else
  result OK "1.결론" "사용자 장애 아님 (오탐 가능성)"
fi
