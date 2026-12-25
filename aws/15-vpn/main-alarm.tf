# 터널이 끊기면 DB 복제가 멈춘다. RPO가 늘어나기 시작하는 시점이라 바로 알아야 한다.
# TunnelState(VpnId 기준): 1 = 두 터널 모두 연결, 0 = 모두 끊김, 그 사이 = 한쪽만 연결
resource "aws_cloudwatch_metric_alarm" "vpn_tunnel" {
  alarm_name        = "${local.namespace}-alarm-vpn-tunnel"
  alarm_description = "Site-to-Site VPN 터널이 하나 이상 끊김"

  namespace   = "AWS/VPN"
  metric_name = "TunnelState"
  dimensions = {
    VpnId = aws_vpn_connection.azure.id
  }

  statistic           = "Minimum"
  period              = local.alarm.period
  evaluation_periods  = local.alarm.evaluation_periods
  datapoints_to_alarm = local.alarm.datapoints_to_alarm
  comparison_operator = "LessThanThreshold"
  threshold           = 1
  treat_missing_data  = "breaching" # 지표가 안 들어오는 것도 끊긴 것으로 본다

  alarm_actions = [local.sns_alert_arn]
  ok_actions    = [local.sns_alert_arn]

  tags = {
    Name = "${local.namespace}-alarm-vpn-tunnel"
  }
}
