#!/usr/bin/env bash
# DR 복제 경보(us-east-1)의 알림 동작 끄기 · 켜기
#   전환(Azure 승격) 뒤에는 복제가 없어서 ReplicaRunning = 0, heartbeat 나이 증가가 정상이다. 그동안 경보 알림을 끈다
#
#   ./dr/monitor/alarms.sh off      failover 6단계(승격) 뒤
#   ./dr/monitor/alarms.sh on       failback 정방향 복제 재연결 뒤
#   ./dr/monitor/alarms.sh status   경보 목록 · 상태 · 알림 동작
#
# 대상: 이름이 ALARM_PREFIX 로 시작하는 경보 (기본 overtheuniverse-ticketservice-alarm-dr-)
#   모니터링 팀이 만드는 경보 이름 약속: ...-alarm-dr-replica-stopped, -replica-lag, -heartbeat-age, -monitor-missing
#   리전 장애 경보(...-alarm-region-down)는 이름이 달라 건드리지 않는다
# 경보가 아직 없거나 권한이 없어도 전환을 막지 않는다(경고만). 권한: cloudwatch:DescribeAlarms, Disable/EnableAlarmActions (aws/55-dr-control-plane)
set -uo pipefail
REGION=${ALARM_REGION:-us-east-1}
PREFIX=${ALARM_PREFIX:-overtheuniverse-ticketservice-alarm-dr-}

names() {
  aws cloudwatch describe-alarms --region "$REGION" --alarm-name-prefix "$PREFIX" \
    --query 'MetricAlarms[].AlarmName' --output text --cli-read-timeout 10 --cli-connect-timeout 5 2>/dev/null | tr '\t' ' ' | tr -d '\r'
}

case "${1:-}" in
  off|on)
    n=$(names)
    if [ -z "$n" ]; then echo "경고: $REGION 에 '$PREFIX' 경보가 없다(아직 안 만들었거나 조회 권한 없음). 건너뛴다" >&2; exit 0; fi
    cmd=$([ "$1" = off ] && echo disable-alarm-actions || echo enable-alarm-actions)
    # shellcheck disable=SC2086
    if aws cloudwatch "$cmd" --region "$REGION" --alarm-names $n --cli-read-timeout 10 --cli-connect-timeout 5 2>/dev/null; then
      echo "DR 경보 알림 $([ "$1" = off ] && echo 끔 || echo 켬): $n"
    else
      echo "경고: DR 경보 알림을 $([ "$1" = off ] && echo 끄지 || echo 켜지) 못했다(권한 cloudwatch:${cmd}). 모니터링 팀에 알린다" >&2
    fi
    ;;
  status)
    aws cloudwatch describe-alarms --region "$REGION" --alarm-name-prefix "$PREFIX" \
      --query 'MetricAlarms[].[AlarmName,StateValue,ActionsEnabled]' --output table
    ;;
  *) sed -n 2,13p "$0"; exit 1 ;;
esac
exit 0
