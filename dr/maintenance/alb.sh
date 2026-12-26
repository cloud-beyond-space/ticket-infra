#!/usr/bin/env bash
# 복귀 점검 중 AWS 입구(ALB)에서 점검 화면 주기
#
#   ./dr/maintenance/alb.sh on       서비스 도메인으로 들어온 요청에 점검 화면(503)을 준다. aws-origin 직접 접속은 앱으로 그대로 간다
#   ./dr/maintenance/alb.sh off      되돌린다
#   ./dr/maintenance/alb.sh status   지금 켜져 있는지, 두 주소의 응답
#   NO_WAIT=1 ./dr/maintenance/alb.sh on   반영을 기다리지 않는다(failover.sh 가 쓴다)
#
# 왜: 복귀 점검(T7a) 중에는 Azure도 앱 0이라 Route 53 주 · 보조가 둘 다 비정상이고, 그러면 Route 53은 주(AWS)로 보낸다
#     스위치 DENY 로는 막을 수 없다. 그래서 EKS 앱이 0일 때는 ALB 기본 503 오류가, EKS 를 되살린 뒤에는 2차 점검이
#     끝나기 전의 AWS 서비스가 사용자에게 나갔다(2026-12-19 웜 리허설에서 확인)
# 어떻게: 팀 Ingress(ticketing/ticketing) 맨 앞에 "Host = 서비스 도메인 → 고정 응답 503 점검 화면" 규칙을 잠깐 넣는다
#   CloudFront 는 사용자의 Host(서비스 도메인)를 그대로 원본에 보낸다(Managed-AllViewer)
#   Route 53 원본 헬스 체크와 우리 점검은 aws-origin 주소라 이 규칙에 걸리지 않는다
#   ALB 고정 응답 본문은 1024바이트 이하라 점검 화면을 짧게 줄여 넣는다(같은 문구 · 색)
# 주의: 팀 Ingress 를 잠깐 바꾼다. 팀이 그 사이 배포(kubectl apply)하면 규칙이 지워진다. 복귀 중에는 배포를 멈춘다
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
[ -f "$ROOT/dr/check/dr-check.env" ] && . "$ROOT/dr/check/dr-check.env"
KCTX_AWS=${KCTX_AWS:-dr-aws}; NS=${APP_NS:-ticketing}; ING=${DR_INGRESS:-ticketing}
SERVICE=${SERVICE_DOMAIN:-${CERT_HOST:-ticket.nyannyanpunch.cloud}}
ORIGIN=${ORIGIN_HOST:-aws-origin.nyannyanpunch.cloud}
ANN='alb.ingress.kubernetes.io/actions.dr-maintenance'
k() { kubectl --context "$KCTX_AWS" -n "$NS" --request-timeout=20s "$@"; }
die() { echo "오류: $*" >&2; exit 1; }

BODY='<!doctype html><html lang="ko"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta http-equiv="refresh" content="30"><title>점검 중 | 미리내 마당</title></head><body style="margin:0;font-family:sans-serif;background:#f4f7f7;color:#1d2b2b;display:flex;min-height:100vh;align-items:center;justify-content:center"><div style="max-width:420px;padding:32px;text-align:center"><div style="color:#0A7C78;font-weight:700">미리내 마당</div><h1 style="font-size:22px">서비스 점검 중입니다</h1><p>더 안정적인 서비스를 위해 잠시 점검하고 있습니다. 예매 내역은 점검이 끝난 뒤 내 예매에서 확인해 주세요.</p><p style="color:#5b6b6b;font-size:14px">이 화면은 30초마다 새로 고쳐집니다.</p></div></body></html>'

is_on() { k get ingress "$ING" -o jsonpath="{.spec.rules[0].host}" 2>/dev/null | grep -qx "$SERVICE"; }
probe() {
  # CloudFront 와 같은 모양: 연결 · 인증서는 aws-origin, HTTP Host 는 서비스 도메인(ALB 인증서는 aws-origin 만 있다)
  echo "서비스 도메인 Host 로 ALB: $(curl -s -o /tmp/dr-mt.$$ -w '%{http_code}' --max-time 8 -H "Host: $SERVICE" "https://$ORIGIN/" || true)$(grep -q 점검 /tmp/dr-mt.$$ 2>/dev/null && echo ' + 점검 화면')"
  echo "aws-origin /api/health/writable: $(curl -s -o /dev/null -w '%{http_code}' --max-time 8 "https://$ORIGIN/api/health/writable" || true)"
  rm -f /tmp/dr-mt.$$
}
wait_state() { # wait_state on|off : ALB 반영 대기(컨트롤러 동기화)
  local want=$1 i c
  for i in $(seq 1 24); do
    c=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 -H "Host: $SERVICE" "https://$ORIGIN/api/version" || true)
    { [ "$want" = on ] && [ "$c" = 503 ]; } || { [ "$want" = off ] && [ "$c" != 503 ]; } && { echo "ALB 반영 ${want} (${i}회, ${c})"; return 0; }
    sleep 5
  done
  echo "경고: 2분 안에 ALB 에 반영되지 않았다(마지막 $c). kubectl describe ingress $ING 로 확인" >&2
}

case "${1:-status}" in
  on)
    if is_on; then echo "이미 켜져 있다"; probe; exit 0; fi
    python3 - "$ANN" "$SERVICE" "$BODY" <<'PY' > /tmp/dr-mt-patch.$$
import json, sys
ann, host, body = sys.argv[1:4]
assert len(body.encode()) <= 1024, f"본문 {len(body.encode())}바이트 > 1024"
action = {"type": "fixed-response", "fixedResponseConfig": {"contentType": "text/html", "statusCode": "503", "messageBody": body}}
print(json.dumps([
  {"op": "add", "path": "/metadata/annotations/" + ann.replace("~", "~0").replace("/", "~1"), "value": json.dumps(action, ensure_ascii=False)},
  {"op": "add", "path": "/spec/rules/0", "value": {"host": host, "http": {"paths": [
    {"path": "/", "pathType": "Prefix", "backend": {"service": {"name": "dr-maintenance", "port": {"name": "use-annotation"}}}}]}}},
], ensure_ascii=False))
PY
    k patch ingress "$ING" --type=json --patch-file /tmp/dr-mt-patch.$$ >/dev/null || { rm -f /tmp/dr-mt-patch.$$; die "Ingress 패치 실패"; }
    rm -f /tmp/dr-mt-patch.$$
    echo "점검 규칙 넣음 ($SERVICE → 503 점검 화면)"
    [ "${NO_WAIT:-}" = 1 ] && exit 0   # 전환 중(장애 주입으로 ALB 가 막혀 있음)에는 기다리지 않는다
    wait_state on; probe ;;
  off)
    if ! is_on; then echo "꺼져 있다"; probe; exit 0; fi
    k patch ingress "$ING" --type=json -p "[{\"op\":\"remove\",\"path\":\"/spec/rules/0\"},{\"op\":\"remove\",\"path\":\"/metadata/annotations/$(echo "$ANN" | sed 's|/|~1|g')\"}]" >/dev/null || die "Ingress 되돌리기 실패"
    echo "점검 규칙 뺌"; wait_state off; probe ;;
  status)
    is_on && echo "점검 규칙: 켜짐" || echo "점검 규칙: 꺼짐"; probe ;;
  *) sed -n 2,6p "$0"; exit 1 ;;
esac
