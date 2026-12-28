#
# Blackbox 검사 실패 지표 필터 (여민님 문서 8행)
# Probe failed 로그를 세어 main-alarm.tf eks_to_aks_failures 경보가 읽는 지표를 만든다
#
resource "aws_cloudwatch_log_metric_filter" "probe" {
  for_each = local.metricfilter.enabled ? toset(local.metricfilter.checks) : toset([])

  name           = "${local.namespace}-metricfilter-probe-${each.key}"
  log_group_name = local.log_group.application
  pattern        = replace(local.metricfilter.pattern, "{check}", each.key)

  metric_transformation {
    name          = "${each.key}Failures"
    namespace     = local.metricfilter.namespace
    value         = "1"
    default_value = "0"
    unit          = "Count"
  }
}
