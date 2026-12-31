#!/usr/bin/env bash
# DR 판단 절차를 한 번에 실행하고 요약과 판단 힌트를 보여 준다. 결과는 dr-logs/에 시각과 함께 남는다.
# 사용: ./dr-status.sh            (1~6번, 동시 실행. PARALLEL=0 이면 차례로)
#       ./dr-status.sh --precheck (0번 사전 점검만)
#       ./dr-status.sh --failback (7~11번 복귀 판단)
DIR="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$DIR/dr-logs"
TS="$(date -u +%Y%m%dT%H%M%SZ)"
export RESULT_FILE="$DIR/dr-logs/result-$TS.tsv"
LOG="$DIR/dr-logs/dr-status-$TS.log"
: > "$RESULT_FILE"

# DR 실행 VM 은 aws · kubectl 을 부를 때마다 credential_process 로 역할을 새로 맡는다. 여러 판단을 동시에 돌리면 그 일이 몰려
# EKS 조회가 제한 시간을 넘기고 "응답 없음"으로 잘못 나온다. 한 번만 받아 이 실행 안에서 같이 쓴다(파일에 남기지 않는다)
if [ -z "${AWS_ACCESS_KEY_ID:-}" ] && [ -n "$(aws configure get credential_process 2>/dev/null)" ]; then
  if cred="$(aws configure export-credentials --format env 2>/dev/null)"; then eval "$cred"; fi
  unset cred
fi

{
  if [ "${1:-}" = "--precheck" ]; then
    bash "$DIR/dr-precheck.sh"
  elif [ "${1:-}" = "--failback" ]; then
    # 터미널이 없으면(dr-watch 가 실행했을 때) 질문 항목은 PENDING 으로 남는다
    if (exec </dev/tty) 2>/dev/null; then bash "$DIR/check-failback-ready.sh" </dev/tty; else bash "$DIR/check-failback-ready.sh" </dev/null; fi
  else
    CHECKS="check-user-impact check-recent-change check-region-scope check-ha-recovery check-azure-ready check-declare-deadline"
    t_start=$(date +%s)
    if [ "${PARALLEL:-1}" = "1" ]; then
      # 1~6번은 서로의 결과를 읽지 않는다(각자 자기 번호의 줄만 센다). 동시에 돌리고 출력은 번호 순서로 보여 준다
      OUT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/drstatus.XXXXXX")"
      pids=""
      for s in $CHECKS; do
        bash "$DIR/$s.sh" > "$OUT_DIR/$s.out" 2>&1 &
        pids="$pids $!"
      done
      for p in $pids; do wait "$p"; done
      for s in $CHECKS; do cat "$OUT_DIR/$s.out"; done
      rm -rf "$OUT_DIR"
    else
      for s in $CHECKS; do bash "$DIR/$s.sh"; done
    fi
    echo
    echo "(1~6번 실행 시간: $(( $(date +%s) - t_start ))초, PARALLEL=${PARALLEL:-1})"
  fi

  echo
  echo "== 요약"
  awk -F'\t' '$3 ~ /결론$/ {printf "%-5s %-10s %s\n", $2, $3, $4}' "$RESULT_FILE"

  if [ "${1:-}" = "--failback" ]; then
    echo
    echo "== 판단 힌트 (복귀 승인은 사람이 한다)"
    echo "→ 결론이 OK면 복귀 승인 요청. 승인 뒤 순서: 점검 화면(Azure 앱 0, read_only ON) → 역방향 복제 따라잡기 → verify-failback --before-promote → RDS 승격 → EKS 앱 복구 → verify-failback --before-switch → 스위치 ALLOW"
  elif [ "${1:-}" != "--precheck" ]; then
    get() { awk -F'\t' -v k="$1" '$3==k {s=$2} END{print s}' "$RESULT_FILE"; }
    echo
    echo "== 판단 힌트 (DR 선언은 사람이 한다)"
    if   [ "$(get 1.결론)" = "OK" ];   then echo "→ 사용자 장애가 아님. 오탐인지 확인하고 종료"
    elif [ "$(get 2.결론)" = "FAIL" ]; then echo "→ 직전 배포·변경이 있음. 롤백·원복 먼저 (DR 아님)"
    elif [ "$(get 3.결론)" != "FAIL" ]; then echo "→ 리전 단위가 아님. AWS 안에서 복구 (HA·재시작, 4번 결과 참고)"
    elif [ "$(get 5.결론)" = "FAIL" ]; then echo "→ 리전 단위 의심이지만 Azure 준비가 안 됨. 선언 보류, Azure 먼저 확인"
    elif [ "$(get 6.결론)" = "FAIL" ]; then echo "→ 리전 단위 + 선언 마감 도달 + Azure 준비 완료 → DR 선언 판단"
    else echo "→ 리전 단위 의심. 선언 마감까지 대기하면서 1분마다 다시 실행"; fi
  fi
  echo
  echo "기록: $RESULT_FILE"
} 2>&1 | tee "$LOG"
