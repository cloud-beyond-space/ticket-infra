#!/usr/bin/env bash
# 사람 승인을 터미널(yes)이나 dr-watch 화면에서 받는다. failover.sh · failback.sh 가 source 한다.
#
# 질문에 닿으면 $LOG_DIR/approval/pending.env 를 쓴다. dr-watch 가 이 파일을 읽어 화면에 띄우고,
# 화면에서 승인하면 같은 폴더에 approved-<ID> 를 만든다. 터미널 입력과 그 파일 중 먼저 온 쪽으로 진행한다.
# 시간이 지나도 스스로 진행하지 않는다. 중단은 터미널에서만 한다(yes 가 아닌 답, Ctrl+C).
#
# confirm <단계 이름> <되돌릴 수 없으면 1> <질문>
#   통과하면 0, yes 가 아닌 답이거나 입력이 닫혔으면 1. 부르는 쪽이 die 한다.

confirm() {
  local step="$1" irreversible="$2" question="$3"
  local dir="${APPROVAL_DIR:-${LOG_DIR:-.}/approval}" id t0 a buf="" src who rc
  mkdir -p "$dir"
  id="$(date -u +%Y%m%dT%H%M%SZ)-$step"
  t0=$(date +%s)
  rm -f "$dir"/approved-* 2>/dev/null   # 지난 질문의 승인 파일이 남아 있으면 지운다
  {
    echo "ID=$id"
    echo "STEP=$step"
    echo "IRREVERSIBLE=$irreversible"
    echo "SCRIPT=$(basename "$0")"
    echo "STRATEGY=${STRATEGY:-}"
    echo "ASKED_AT=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "LABEL=$question"
  } > "$dir/pending.env.tmp" && mv "$dir/pending.env.tmp" "$dir/pending.env"

  printf '%s [yes/N] (dr-watch 화면에서도 승인할 수 있다) ' "$question"
  while :; do
    if [ -f "$dir/approved-$id" ]; then
      who="$(head -n 1 "$dir/approved-$id" | tr -d '\r')"; src="화면"; echo; break
    fi
    a=""
    if read -r -t 2 a; then
      a="$buf$a"
      if [ "$a" = yes ]; then src="터미널"; who="${USER:-${USERNAME:-?}}"; break; fi
      rm -f "$dir/pending.env"; return 1
    else
      rc=$?
      # 128 초과는 2초가 지난 것이다. 치다 만 글자는 a 에 들어 있으므로 이어 붙인다. 그 밖은 입력이 닫힌 것이다
      if [ "$rc" -gt 128 ]; then buf="$buf$a"; else rm -f "$dir/pending.env"; return 1; fi
    fi
  done
  rm -f "$dir/pending.env" "$dir/approved-$id"
  if command -v log >/dev/null 2>&1; then
    log "승인: $step ($src, ${who:-?}, $(( $(date +%s) - t0 ))초 대기)"
  fi
  return 0
}
