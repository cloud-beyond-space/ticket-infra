# 경보 알림 경로와 규칙. 콘솔로 만들던 것을 코드로 옮겼다(2026-12-27)
#   경보 → 작업 그룹(ticket-ops-alerts) → 메일 · Logic App(la-ticket-dr-jira-notifier) → Jira 이슈
# Logic App 정의와 작업 그룹은 ARM 템플릿(arm/jira-notifier.json)으로 함께 배포한다.
# 작업 그룹이 Logic App 의 호출 주소(서명 포함)를 알아야 하는데, 템플릿 안에서 읽으면 그 주소가 코드나 출력에 남지 않는다

resource "azurerm_resource_group_template_deployment" "jira_notifier" {
  name                = "ticket-dr-jira-notifier"
  resource_group_name = local.resource_group_name
  deployment_mode     = "Incremental"
  template_content    = file("${path.module}/arm/jira-notifier.json")

  parameters_content = jsonencode({
    workflowName         = { value = local.alert.logic_app_name }
    actionGroupName      = { value = local.alert.action_group_name }
    actionGroupShortName = { value = local.alert.action_group_short_name }
    location             = { value = local.location }
    jiraEmail            = { value = var.jira_email }
    jiraApiToken         = { value = var.jira_api_token }
    alertEmails          = { value = var.alert_emails }
    tags                 = { value = local.alert.tags }
  })
}

locals {
  action_group_id = "${data.azurerm_resource_group.core.id}/providers/Microsoft.Insights/actionGroups/${local.alert.action_group_name}"
}

# 교차 감시(AKS → EKS). 클러스터 안의 blackbox 결과(probe_success)가 작업 영역에 들어온 것을 본다
resource "azurerm_monitor_alert_prometheus_rule_group" "probes" {
  name                = "ticket-aks-to-eks-probes"
  resource_group_name = local.resource_group_name
  location            = local.location
  rule_group_enabled  = true
  interval            = "PT1M"
  scopes              = [azurerm_monitor_workspace.this.id]

  dynamic "rule" {
    for_each = jsondecode(file("${path.module}/rules/aks-to-eks-probes.json"))

    content {
      alert      = rule.value.alert
      enabled    = rule.value.enabled
      expression = rule.value.expression
      for        = rule.value.for
      severity   = rule.value.severity
      labels     = rule.value.labels

      annotations = rule.value.summary == null ? {} : { summary = rule.value.summary }

      action {
        action_group_id = local.action_group_id
      }

      alert_resolution {
        auto_resolved   = true
        time_to_resolve = "PT5M"
      }
    }
  }

  depends_on = [azurerm_resource_group_template_deployment.jira_notifier]
}

resource "azurerm_monitor_metric_alert" "aks_cpu" {
  name                = "ticket-ops-alert-aks-cpu"
  resource_group_name = local.resource_group_name
  scopes              = [data.azurerm_kubernetes_cluster.this.id]
  description         = file("${path.module}/text/aks-cpu.md")
  severity            = 2
  frequency           = "PT5M"
  window_size         = "PT5M"
  auto_mitigate       = true

  criteria {
    metric_namespace = "Microsoft.ContainerService/managedClusters"
    metric_name      = "node_cpu_usage_percentage"
    aggregation      = "Average"
    operator         = "GreaterThan"
    threshold        = 80
  }

  action {
    action_group_id = local.action_group_id
  }

  tags = {
    Environment = var.env
    Project     = local.project
    Purpose     = "cpu-monitoring"
    Service     = "AKS"
  }

  depends_on = [azurerm_resource_group_template_deployment.jira_notifier]
}
