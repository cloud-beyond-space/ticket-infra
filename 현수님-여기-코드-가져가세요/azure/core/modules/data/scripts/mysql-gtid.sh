#!/usr/bin/env bash
# MySQL Flexible Server의 GTID를 켠다(terraform_data.mysql_gtid가 실행)
#   - enforce_gtid_consistency를 먼저 ON으로 둔다
#   - gtid_mode는 OFF → OFF_PERMISSIVE → ON_PERMISSIVE → ON 한 단계씩만 바꿀 수 있다
# 입력(환경 변수): RG, SERVER, TARGET(gtid_mode 목표값)
set -euo pipefail

steps=(OFF OFF_PERMISSIVE ON_PERMISSIVE ON)

current() {
  az mysql flexible-server parameter show -g "$RG" -s "$SERVER" -n gtid_mode --query value -o tsv
}

set_param() {
  az mysql flexible-server parameter set -g "$RG" -s "$SERVER" -n "$1" -v "$2" -o none --only-show-errors
}

set_param enforce_gtid_consistency ON

for _ in "${steps[@]}"; do
  now=$(current)
  [ "$now" = "$TARGET" ] && break

  next=""
  for i in "${!steps[@]}"; do
    if [ "${steps[$i]}" = "$now" ]; then
      next="${steps[$((i + 1))]:-}"
    fi
  done
  [ -n "$next" ] || { echo "gtid_mode: 알 수 없는 현재 값 '$now'" >&2; exit 1; }

  echo "gtid_mode: $now -> $next"
  set_param gtid_mode "$next"
done

echo "gtid_mode=$(current), enforce_gtid_consistency=ON"
