#!/usr/bin/env bash
# DR 단계 지표 DRPhase 를 CloudWatch(METRIC_REGION, 기본 ap-northeast-2, DR/Test)에 올린다. dr-monitor 지표와 같은 리전이다(dr-watch config 의 drtest.region 도 같게). dr-watch(시연 감시 화면)가 회차 기록에 단계를 찍는 데 쓴다
#
#   ./dr/phase.sh <0~7> [UTC 시각]     예) ./dr/phase.sh 2      ./dr/phase.sh 0 2026-12-20T05:00:00Z
#
# inject.sh(T0), failover.sh(T2 · T3 · T4 · T5 · T6)가 로그를 남길 때 같이 부른다. T1(감지)은 사람이 dr-watch 버튼으로 찍는다
# 지표 시각(--timestamp)은 실제 단계 시각이다. 정확한 시각의 원본은 dr/dr-logs/*.log 다
# 올리기에 실패해도(권한 · 네트워크) 전환을 막지 않는다. 경고만 남긴다
# METRIC_REGION 이 없으면 dr-check.env 의 값을 쓴다 (dr-monitor 를 AKS · us-east-1 로 옮기면 거기서 한 번에 바꾼다)
if [ -z "${METRIC_REGION:-}" ]; then _e="$(cd "$(dirname "$0")" && pwd)/check/dr-check.env"; [ -f "$_e" ] && METRIC_REGION=$(sed -n 's/^METRIC_REGION=\([^ #]*\).*/\1/p' "$_e" | tail -1); fi
n="${1:?단계 번호 0~7}"; ts="${2:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}"
case "$n" in [0-7]) ;; *) echo "단계 번호는 0~7" >&2; exit 1 ;; esac
if aws cloudwatch put-metric-data --region "${METRIC_REGION:-ap-northeast-2}" --namespace "${METRIC_NAMESPACE:-DR/Test}" \
     --metric-data "MetricName=DRPhase,Value=$n,Unit=None,Timestamp=$ts" --cli-read-timeout 10 --cli-connect-timeout 5 2>/dev/null; then
  echo "DRPhase T$n 올림 ($ts)"
else
  echo "경고: DRPhase T$n 을 올리지 못했다(권한 cloudwatch:PutMetricData · 네트워크). dr-watch 에서 버튼으로 찍는다" >&2
fi
exit 0
