# 공유 감시 화면(통합 문서). 모니터링 담당의 개인 대시보드에 있던 위젯 4개를 팀이 같이 볼 수 있게 옮겼다(2026-12-27)
#   01A · 01B : AKS → EKS 교차 감시. 관리형 Prometheus(이 스택의 작업 영역)를 PromQL 로 읽는다
#   02A · 02B : Pod 상태와 오류 로그. core 의 Log Analytics 작업 영역을 KQL 로 읽는다
# 개인 대시보드의 쿼리 원문은 받지 못해 보고서의 설명에 맞춰 새로 썼다

data "azurerm_log_analytics_workspace" "main" {
  name                = "${local.namespace}-log-main"
  resource_group_name = local.resource_group_name
}

locals {
  workbook = {
    id           = "d209f3b2-fdc6-41cc-ad6c-a4e704a2b02a" # 통합 문서 이름은 GUID 여야 한다. 바꾸면 새로 만들어진다
    display_name = "TicketService DR 감시 (AKS)"
    app_ns       = "ticketing"
    probe_filter = "job=\"ticket-remote\",dr_source=\"aks-${var.env}\""
  }

  workbook_prom = { for k, metric in {
    "01A" = "probe_success"
    "01B" = "probe_http_status_code"
    } : k => jsonencode({
      version        = "PrometheusQueryProvider/1.0" # 통합 문서가 PromQL 을 저장하는 형식. 포털 편집기의 JSON 과 같다
      customEndpoint = false
      queryText      = "max by (check) (last_over_time(${metric}{${local.workbook.probe_filter}}[90s]))"
      type           = "query_range"
  }) }

  workbook_items = [
    {
      type    = 1
      name    = "intro"
      content = { json = "## AKS → EKS 교차 감시와 AKS 앱 상태\n01A · 01B 는 값이 없으면 \"표본 없음\"이다. 성공 · 실패를 판단할 수 없으니 감시 Pod(monitoring/ticket-warm-monitor)와 remote_write 를 확인한다." }
    },
    {
      type = 3
      name = "01A"
      content = {
        version                 = "KqlItem/1.0"
        title                   = "01A 경로별 성공 여부 (1 = 성공, 0 = 실패. 90초 안의 마지막 표본)"
        query                   = local.workbook_prom["01A"]
        size                    = 1
        timeContext             = { durationMs = 3600000 }
        queryType               = 16
        resourceType            = "microsoft.monitor/accounts"
        crossComponentResources = [azurerm_monitor_workspace.this.id]
        visualization           = "linechart"
      }
    },
    {
      type = 3
      name = "01B"
      content = {
        version                 = "KqlItem/1.0"
        title                   = "01B 경로별 HTTP 응답 코드 (200 = 정상, 0 = 응답 없음)"
        query                   = local.workbook_prom["01B"]
        size                    = 1
        timeContext             = { durationMs = 3600000 }
        queryType               = 16
        resourceType            = "microsoft.monitor/accounts"
        crossComponentResources = [azurerm_monitor_workspace.this.id]
        visualization           = "linechart"
      }
    },
    {
      type = 3
      name = "02A"
      content = {
        version                 = "KqlItem/1.0"
        title                   = "02A 최근 5분 앱별 Pod 상태 (대기 중 backend 는 0~1개가 정상)"
        query                   = "KubePodInventory\n| where TimeGenerated > ago(5m)\n| where Namespace == \"${local.workbook.app_ns}\"\n| extend app = tostring(todynamic(PodLabel)[0].app)\n| summarize arg_max(TimeGenerated, PodStatus) by Name, app\n| summarize pods = count(), lastSeenUtc = max(TimeGenerated) by app, PodStatus\n| order by app asc"
        size                    = 1
        queryType               = 0
        resourceType            = "microsoft.operationalinsights/workspaces"
        crossComponentResources = [data.azurerm_log_analytics_workspace.main.id]
        visualization           = "table"
      }
    },
    {
      type = 3
      name = "02B"
      content = {
        version                 = "KqlItem/1.0"
        title                   = "02B 최근 1시간 컨테이너 오류 로그 (비어 있어도 무오류라고 단정하지 않는다. 수집 여부를 같이 본다)"
        query                   = "ContainerLogV2\n| where TimeGenerated > ago(1h)\n| where PodNamespace == \"${local.workbook.app_ns}\"\n| where LogLevel in (\"error\", \"critical\", \"warning\") or tostring(LogMessage) has_any (\"ERROR\", \"Exception\")\n| project TimeGenerated, PodName, ContainerName, LogLevel, LogMessage = substring(tostring(LogMessage), 0, 400)\n| order by TimeGenerated desc\n| take 200"
        size                    = 0
        queryType               = 0
        resourceType            = "microsoft.operationalinsights/workspaces"
        crossComponentResources = [data.azurerm_log_analytics_workspace.main.id]
        visualization           = "table"
      }
    },
  ]
}

resource "azurerm_application_insights_workbook" "dr" {
  name                = local.workbook.id
  resource_group_name = local.resource_group_name
  location            = local.location
  display_name        = local.workbook.display_name
  category            = "workbook"
  source_id           = lower(azurerm_monitor_workspace.this.id)

  data_json = jsonencode({
    version             = "Notebook/1.0"
    items               = local.workbook_items
    fallbackResourceIds = [azurerm_monitor_workspace.this.id]
  })

  tags = {
    Environment = var.env
    Project     = local.project
    Purpose     = "dr-monitoring"
  }
}
