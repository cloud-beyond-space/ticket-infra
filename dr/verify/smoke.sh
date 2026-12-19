#!/usr/bin/env bash
# 예매 흐름 스모크: 실제 사용자와 같은 순서로 한 번 예매하고 바로 취소한다 (앱 Ticket 2a1267b 기준)
#   1 세션 · CSRF   GET  /api/auth/me                      → 세션 쿠키, csrfToken
#   2 로그인        POST /api/auth/login (없으면 signup)     X-CSRF-Token
#   3 공연 찾기     GET  /api/shows?status=ON_SALE → GET /api/shows/{id} 의 performances[status=ON_SALE]
#   4 대기열        POST /api/queue/enter → GET /api/queue/status (X-Queue-Token) 가 ADMITTED 될 때까지
#   5 좌석 선점     GET  /api/performances/{id}/seats → AVAILABLE 1석 → POST /api/performances/{id}/holds
#   6 예매 확정     POST /api/reservations (Idempotency-Key UUID, X-Queue-Token)
#   7 확인 · 취소   GET  /api/me/reservations (CONFIRMED) → POST /api/me/reservations/{code}/cancel (CANCELLED)
#   8 대기열 나가기 DELETE /api/queue
#
#   ./smoke.sh <기본 주소> [추가 curl 인자...]
#   예) ./smoke.sh https://aws-origin.nyannyanpunch.cloud
#       ./smoke.sh https://ticket.nyannyanpunch.cloud --resolve ticket.nyannyanpunch.cloud:443:20.41.107.87   (App Gateway 직접)
#
# 출력: 단계마다 "OK|FAIL <단계> <설명>". 마지막에 "SITE <site>", "RESERVATION <code>"
# 종료 코드: 0 = 모두 통과, 1 = 실패
#
# 테스트 계정(환경 변수, 파일에 두지 않는다)
#   SMOKE_EMAIL     기본 dr-smoke@nyannyanpunch.cloud
#   SMOKE_PASSWORD  필수. 처음이면 이 값으로 가입한다(8자 이상)
#   SMOKE_QUEUE_WAIT 대기열 입장 최대 대기(초). 기본 120
#
# 주의: 실제 DB에 예매 1건을 만들고 바로 취소한다(좌석은 다시 풀린다). 예매 코드는 결과에 남는다
set -uo pipefail
BASE="${1:?기본 주소}"; shift
EXTRA=("$@")
EMAIL=${SMOKE_EMAIL:-}; EMAIL=${EMAIL:-dr-smoke@nyannyanpunch.cloud}
PASS=${SMOKE_PASSWORD:-}
WAIT=${SMOKE_QUEUE_WAIT:-120}
JAR=$(mktemp); trap 'rm -f "$JAR"' EXIT
csrf=""; qtok=""

ok()   { echo "OK    $1 $2"; }
fail() { echo "FAIL  $1 $2"; leave; exit 1; }
j() { python3 -c 'import json,sys
d=json.load(sys.stdin)
for k in sys.argv[1].split("."):
    d = d[int(k)] if isinstance(d, list) else d.get(k) if isinstance(d, dict) else None
    if d is None: break
print("" if d is None else d)' "$1" 2>/dev/null; }
# req <METHOD> <path> [json body] → 본문, 마지막 줄에 HTTP 코드
req() {
  local m="$1" p="$2" b="${3:-}" h=(-H "Accept: application/json")
  [ -n "$csrf" ] && h+=(-H "X-CSRF-Token: $csrf")
  [ -n "$qtok" ] && h+=(-H "X-Queue-Token: $qtok")
  [ -n "$b" ] && h+=(-H "Content-Type: application/json" --data "$b")
  [ -n "${IDEM:-}" ] && h+=(-H "Idempotency-Key: $IDEM")
  curl -s --max-time 10 -b "$JAR" -c "$JAR" -X "$m" "${h[@]}" ${EXTRA[@]+"${EXTRA[@]}"} -w '\n%{http_code}' "$BASE$p"
}
body() { sed '$d'; }
code() { tail -n1; }
leave() { [ -n "$qtok" ] && req DELETE /api/queue >/dev/null 2>&1; qtok=""; }

[ -n "$PASS" ] || { echo "FAIL  0.준비 SMOKE_PASSWORD 가 없다(테스트 계정 비밀번호를 환경 변수로)"; exit 1; }

echo "..    시작 $BASE" >&2
r=$(req GET /api/version); echo "SITE $(echo "$r" | body | j site)"

r=$(req GET /api/auth/me); [ "$(echo "$r" | code)" = 200 ] || fail "1.세션" "$(echo "$r" | code)"
csrf=$(echo "$r" | body | j csrfToken); [ -n "$csrf" ] || fail "1.세션" "csrfToken 없음"; ok "1.세션" "CSRF 받음"

lb=$(python3 -c 'import json,sys;print(json.dumps({"email":sys.argv[1],"password":sys.argv[2]}))' "$EMAIL" "$PASS")
r=$(req POST /api/auth/login "$lb"); c=$(echo "$r" | code)
if [ "$c" != 200 ]; then
  sb=$(python3 -c 'import json,sys;print(json.dumps({"email":sys.argv[1],"password":sys.argv[2],"name":"DR 점검"}))' "$EMAIL" "$PASS")
  r=$(req POST /api/auth/signup "$sb"); c=$(echo "$r" | code)
  [ "$c" = 201 ] || fail "2.로그인" "login · signup 실패 ($c $(echo "$r" | body | j error.code))"
  ok "2.로그인" "테스트 계정 새로 가입"
else ok "2.로그인" "$EMAIL"; fi
csrf=$(echo "$r" | body | j csrfToken)

r=$(req GET "/api/shows?status=ON_SALE"); [ "$(echo "$r" | code)" = 200 ] || fail "3.공연" "목록 $(echo "$r" | code)"
perf=""
for sid in $(echo "$r" | body | python3 -c 'import json,sys;[print(s["id"]) for s in json.load(sys.stdin).get("shows",[])]' 2>/dev/null | head -5); do
  perf=$(req GET "/api/shows/$sid" | body | python3 -c 'import json,sys
d=json.load(sys.stdin)
p=[x["id"] for x in d.get("performances",[]) if x.get("status")=="ON_SALE"]
print(p[0] if p else "")' 2>/dev/null)
  [ -n "$perf" ] && break
done
[ -n "$perf" ] || fail "3.공연" "판매 중인 회차 없음"; ok "3.공연" "공연 $sid 회차 $perf"

r=$(req POST /api/queue/enter "{\"performanceId\":$perf}"); [ "$(echo "$r" | code)" = 200 ] || fail "4.대기열" "입장 $(echo "$r" | code) $(echo "$r" | body | j error.code)"
qtok=$(echo "$r" | body | j queueToken); st=$(echo "$r" | body | j status)
end=$(( $(date +%s) + WAIT ))
while [ "$st" != ADMITTED ]; do
  [ "$(date +%s)" -lt "$end" ] || fail "4.대기열" "${WAIT}초 안에 입장 못 함 (순번 $(echo "$r" | body | j position))"
  sleep 3; r=$(req GET /api/queue/status); st=$(echo "$r" | body | j status)
  echo "..    4.대기열 $st 순번 $(echo "$r" | body | j position) (HTTP $(echo "$r" | code))" >&2
done
ok "4.대기열" "입장"

r=$(req GET "/api/performances/$perf/seats"); [ "$(echo "$r" | code)" = 200 ] || fail "5.좌석" "조회 $(echo "$r" | code)"
seat=$(echo "$r" | body | python3 -c 'import json,sys
s=[x["id"] for x in json.load(sys.stdin).get("seats",[]) if x.get("status")=="AVAILABLE"]
print(s[-1] if s else "")' 2>/dev/null)
[ -n "$seat" ] || fail "5.좌석" "빈 좌석 없음"
r=$(req POST "/api/performances/$perf/holds" "{\"seatIds\":[$seat]}"); [ "$(echo "$r" | code)" = 201 ] || fail "5.좌석" "선점 $(echo "$r" | code) $(echo "$r" | body | j error.code)"
hold=$(echo "$r" | body | j holdId); ok "5.좌석" "좌석 $seat 선점"

IDEM=$(python3 -c 'import uuid;print(uuid.uuid4())')
r=$(req POST /api/reservations "{\"holdId\":\"$hold\"}"); IDEM=""
[ "$(echo "$r" | code)" = 201 ] || fail "6.예매" "확정 $(echo "$r" | code) $(echo "$r" | body | j error.code)"
rc=$(echo "$r" | body | j code); ok "6.예매" "예매 $rc"; echo "RESERVATION $rc"

st=$(req GET /api/me/reservations | body | python3 -c 'import json,sys
r=[x for x in json.load(sys.stdin).get("reservations",[]) if x.get("code")==sys.argv[1]]
print(r[0]["status"] if r else "")' "$rc" 2>/dev/null)
[ "$st" = CONFIRMED ] || fail "7.확인" "내 예매에 없음 또는 $st"
r=$(req POST "/api/me/reservations/$rc/cancel"); st=$(echo "$r" | body | j status)
[ "$(echo "$r" | code)" = 200 ] && [ "$st" = CANCELLED ] || fail "7.취소" "$(echo "$r" | code) $st"
ok "7.확인 · 취소" "CONFIRMED → CANCELLED"

leave; ok "8.대기열" "나감"
exit 0
