#!/usr/bin/env bash
# ACME DNS-01 검증을 "사람이 TXT를 넣는" 방식으로 처리한다(lego exec 공급자가 부른다)
#   present <레코드 이름> <값> : 넣어야 할 TXT를 bootstrap-state/.acme-challenge 에 적는다. DNS 관리자가 그 레코드를 넣으면
#                               terraform(lego)이 권한 있는 이름 서버에서 값을 확인하고 발급을 이어 간다
#   cleanup <레코드 이름> <값> : 파일에 "지워도 된다"고 적는다. 레코드는 DNS 관리자가 지운다
set -eu
OUT="$(cd "$(dirname "$0")/.." && pwd)/.acme-challenge"
umask 077

case "${1:-}" in
  present)
    {
      echo "type=TXT"
      echo "name=${2%.}"
      echo "value=$3"
      echo "ttl=60"
      echo "requested_at=$(date -Is)"
    } > "$OUT"
    ;;
  cleanup)
    echo "done_at=$(date -Is) (레코드를 지워도 된다)" >> "$OUT"
    ;;
  *)
    exit 0
    ;;
esac
