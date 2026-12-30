#
# Blackbox 검사 실패 지표 필터 (DR-171 07 문서)
# Probe failed 로그를 세어 main-alarm.tf eks_to_aks_failures 경보가 읽는 지표를 만든다
#
resource "aws_cloudwatch_log_metric_filter" "probe" {
  for_each = local.metricfilter.enabled ? toset(local.metricfilter.checks) : toset([])

  name           = "ticket-dr-eks-to-aks-${each.key}"
  log_group_name = local.log_group.application
  pattern        = replace(local.metricfilter.pattern != null ? local.metricfilter.pattern : "", "{check}", each.key)

  metric_transformation {
    name          = "${each.key}Failures"
    namespace     = local.metricfilter.namespace
    value         = "1"
    default_value = "0"
    unit          = "Count"
  }

  # 패턴 없이 켜면 모든 로그를 센다. 켜기 전에 pattern 을 넣어야 한다
  lifecycle {
    precondition {
      condition     = local.metricfilter.pattern != null
      error_message = "locals.tf metricfilter.pattern 을 넣은 뒤 enabled = true 로 바꾼다."
    }
  }
}
