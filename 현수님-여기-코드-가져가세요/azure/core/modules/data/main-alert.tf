# MySQL 복제 경보. 설정은 locals.tf 의 mysql_alert 참고
# 대기 상태에서 Azure MySQL은 RDS의 data-in 복제본이다. 복제가 밀리거나 멈추면 장애 조치 때 잃는 데이터(RPO)가 늘어난다
#
# Microsoft Learn(Monitoring data reference for Azure Database for MySQL)으로 확인한 것
#   - 네임스페이스 Microsoft.DBforMySQL/flexibleServers, 수집 주기 PT1M, 차원 없음
#   - replication_lag (Replication Lag In Seconds, 초, Average · Maximum · Minimum)
#   - Replica_IO_Running · Replica_SQL_Running (1 = 실행 중, 0 = 멈춤, Maximum)
#     data-in 복제 문서가 복제 상태를 이 두 지표로 보라고 안내한다
# 확인 필요
#   - replication_lag 설명은 "복제본 서버에서만 제공"이다. 읽기 복제본이 아닌 data-in 복제본에서도 나오는지는 문서에 없다
#     복제를 건 뒤 지표 탐색기에서 값이 찍히는지 본다. 안 나오면 lag 규칙은 평가할 데이터가 없어 울리지 않는다
#   - 복제를 걸기 전이나 끊은 뒤(장애 조치 후)에 IO · SQL 지표가 0 으로 나오면 계속 울린다
#     그래서 복제가 걸려 있는 동안만 켠다(mysql_alert.enabled). 장애 조치 뒤에는 끈다
resource "azurerm_monitor_action_group" "mysql" {
  count = local.mysql_alert.enabled ? 1 : 0

  name                = local.mysql_alert.action_group.name
  resource_group_name = local.resource_group_name
  short_name          = local.mysql_alert.action_group.short_name

  # 받는 주소는 변수(alert_emails)로만 받는다. 비어 있으면 경보는 기록만 되고 메일은 가지 않는다
  dynamic "email_receiver" {
    for_each = local.mysql_alert.emails

    content {
      name                    = "email-${email_receiver.key}"
      email_address           = email_receiver.value
      use_common_alert_schema = true
    }
  }

  tags = merge(local.tags, {
    Name = local.mysql_alert.action_group.name
  })
}

resource "azurerm_monitor_metric_alert" "mysql" {
  for_each = local.mysql_alert.enabled ? local.mysql_alert.rule : {}

  name                = "${local.namespace}-alert-mysql-repl-${each.key}"
  resource_group_name = local.resource_group_name
  scopes              = [azurerm_mysql_flexible_server.this.id]

  description = each.value.description
  severity    = each.value.severity

  frequency   = local.mysql_alert.frequency
  window_size = local.mysql_alert.window_size

  # 조건이 풀리면 경보도 자동으로 해제한다
  auto_mitigate = true

  criteria {
    metric_namespace = local.mysql_alert.metric_namespace
    metric_name      = each.value.metric_name
    aggregation      = each.value.aggregation
    operator         = each.value.operator
    threshold        = each.value.threshold
  }

  action {
    action_group_id = azurerm_monitor_action_group.mysql[0].id
  }

  tags = merge(local.tags, {
    Name = "${local.namespace}-alert-mysql-repl-${each.key}"
  })
}
