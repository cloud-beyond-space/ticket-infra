#!/usr/bin/env bash
# 3. 리전 단위 장애인가? (리전 공용 기능이 두 AZ 모두에서 실패하는지)
source "$(dirname "$0")/dr-lib.sh"
section "3. 리전 범위 확인 $(now_utc)"

nodes="$(kq "$KCTX_AWS" get nodes -L topology.kubernetes.io/zone --no-headers)"
if [ -z "$nodes" ]; then
  result FAIL "3.EKS API" "응답 없음"
else
  result OK "3.EKS API" "응답함"
  printf '%s\n' "$nodes" | awk '{z=$NF; t[z]++; if($2=="Ready") r[z]++} END{for(z in t) printf "%s %d %d\n", z, r[z]+0, t[z]}' |
  while read -r z r t; do
    if [ "$r" -eq 0 ]; then result FAIL "3.노드 $z" "Ready 0/$t"
    elif [ "$r" -lt "$t" ]; then result WARN "3.노드 $z" "Ready $r/$t"
    else result OK "3.노드 $z" "Ready $r/$t"; fi
  done
fi

pods="$(kq "$KCTX_AWS" -n "$DIAG_NS" get pods -l "$DIAG_LABEL" --field-selector=status.phase=Running \
         -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.nodeName}{"\n"}{end}')"
if [ -z "$pods" ]; then
  result WARN "3.진단 파드" "조회 실패 (EKS API 무응답이거나 진단 파드 없음)"
else
  seen=" "
  printf '%s\n' "$pods" | while read -r pod node; do
    [ -z "$pod" ] && continue
    z="$(kq "$KCTX_AWS" get node "$node" -o jsonpath='{.metadata.labels.topology\.kubernetes\.io/zone}')"
    case "$seen" in *" $z "*) continue ;; esac
    seen="$seen$z "
    fail=0
    for _ in 1 2 3 4 5; do
      kq "$KCTX_AWS" -n "$DIAG_NS" exec "$pod" -- dig +short +time=2 +tries=1 @"$VPC_DNS" "$RDS_HOST" | grep -q . || fail=$((fail+1))
    done
    if [ "$fail" -eq 5 ]; then result FAIL "3.VPC DNS $z" "5회 연속 실패"
    elif [ "$fail" -gt 0 ]; then result WARN "3.VPC DNS $z" "5회 중 ${fail}회 실패"
    else result OK "3.VPC DNS $z" "정상"; fi

    if kq "$KCTX_AWS" -n "$DIAG_NS" exec "$pod" -- nc -z -w 3 "$RDS_HOST" 3306 >/dev/null; then
      result OK "3.RDS 연결 $z" "3306 연결됨"
    else
      result FAIL "3.RDS 연결 $z" "3306 연결 실패"
    fi

    if [ -n "${APP_SVC_URL:-}" ]; then
      c="$(kq "$KCTX_AWS" -n "$DIAG_NS" exec "$pod" -- curl -s -o /dev/null -w '%{http_code}' --max-time 3 "$APP_SVC_URL")"
      case "$c" in 2*) result OK "3.파드 직접 $z" "$c" ;; *) result FAIL "3.파드 직접 $z" "${c:-000}" ;; esac
    fi
  done
fi

c="$(http_code "$ALB_URL")"
case "$c" in 2*|3*) result OK "3.ALB 경유" "$c" ;; *) result FAIL "3.ALB 경유" "$c" ;; esac

if aws_q sts get-caller-identity --region "$AWS_REGION" >/dev/null; then result OK "3.서울 API" "응답함 (보조)"
else result FAIL "3.서울 API" "응답 없음 (보조 근거)"; fi

# 같은 기능이 두 AZ 이상에서 실패하면 리전 단위로 본다
dns="$(count_status '3.VPC DNS' FAIL)"; rds="$(count_status '3.RDS 연결' FAIL)"
nodef="$(count_status '3.노드' FAIL)"; alb="$(count_status '3.ALB' FAIL)"; pod="$(count_status '3.파드 직접' FAIL)"
eks="$(count_status '3.EKS API' FAIL)"
if [ "$dns" -ge 2 ] || [ "$rds" -ge 2 ] || [ "$nodef" -ge 2 ] || { [ "$alb" -ge 1 ] && [ "$pod" -eq 0 ] && [ -n "$pods" ]; } || { [ "$eks" -ge 1 ] && [ "$(count_status '3.서울 API' FAIL)" -ge 1 ]; }; then
  result FAIL "3.결론" "리전 단위 장애 의심 (리전 공용 기능이 두 AZ에서 실패)"
elif [ "$dns" -eq 1 ] || [ "$rds" -eq 1 ] || [ "$nodef" -eq 1 ]; then
  result WARN "3.결론" "한 AZ만 이상 → HA로 처리 (4번)"
else
  result OK "3.결론" "리전 공용 기능 정상 → 앱·DB 개별 문제 (4번)"
fi
