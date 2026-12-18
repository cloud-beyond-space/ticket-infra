#!/usr/bin/env bash
# 2. 우리 탓이 아닌가? (최근 배포·인프라 변경·인증서)
source "$(dirname "$0")/dr-lib.sh"
section "2. 최근 변경 확인 (최근 ${CHANGE_WINDOW_MIN:-30}분) $(now_utc)"
since="$(ago_utc "${CHANGE_WINDOW_MIN:-30}")"

newest="$(kq "$KCTX_AWS" -n "$APP_NS" get rs --sort-by=.metadata.creationTimestamp \
           -o jsonpath='{.items[-1:].metadata.creationTimestamp}')"
if [ -z "$newest" ]; then result WARN "2.최근 배포" "조회 실패 (EKS API 무응답이면 3번 근거)"
elif [[ "$newest" > "$since" ]]; then result FAIL "2.최근 배포" "직전 배포 있음 ($newest) → 롤백 먼저"
else result OK "2.최근 배포" "직전 배포 없음 (마지막 $newest)"; fi

ev="$(aws_q cloudtrail lookup-events --region "$AWS_REGION" --start-time "$since" \
        --lookup-attributes AttributeKey=ReadOnly,AttributeValue=false --max-results 50 \
        --query 'Events[].[EventTime,EventName,Username]' --output text)"
if [ $? -ne 0 ] && [ -z "$ev" ]; then
  result WARN "2.인프라 변경" "CloudTrail 조회 실패"
else
  pat='SecurityGroup|NetworkAcl|DBInstance|DBCluster|LoadBalancer|Listener|TargetGroup|ChangeResourceRecordSets|UpdateCluster|Nodegroup|Route|Vpn'
  hits="$(printf '%s\n' "$ev" | grep -E "$pat" || true)"
  for u in ${IGNORE_USERS:-}; do hits="$(printf '%s\n' "$hits" | grep -v -w "$u" || true)"; done
  hits="$(printf '%s\n' "$hits" | grep . || true)"
  if [ -n "$hits" ]; then
    result FAIL "2.인프라 변경" "변경 있음 → 되돌릴지 확인"
    printf '%s\n' "$hits" | head -10 | sed 's/^/        /'
  else
    result OK "2.인프라 변경" "관련 변경 없음"
  fi
fi

if [ -n "${CERT_HOST:-}" ]; then
  cert="$(echo | openssl s_client -servername "$CERT_HOST" -connect "$CERT_HOST:443" 2>/dev/null)"
  if [ -z "$cert" ]; then result WARN "2.인증서" "가져오지 못함"
  elif echo "$cert" | openssl x509 -noout -checkend 0 >/dev/null 2>&1; then result OK "2.인증서" "유효"
  else result FAIL "2.인증서" "만료됨"; fi
fi

if [ "$(count_status 2. FAIL)" -eq 0 ]; then result OK "2.결론" "우리 쪽 변경 없음 → 3번으로"
else result FAIL "2.결론" "우리 쪽 원인 의심 → 롤백·원복 후 1번 다시"; fi
