locals {
  org       = "OverTheUniverse"
  project   = "TicketService"
  namespace = "${local.org}-${local.project}-${var.env}"
  location  = "koreacentral"

  # core의 리소스 그룹 · 클러스터 이름과 같은 규칙이다
  resource_group_name = "${local.namespace}-rg-core"
  aks = {
    name = "${local.namespace}-aks-main"
  }

  # 이름 · 태그는 예전에 콘솔 · CLI로 만들었던 리소스의 값을 그대로 쓴다. 바꾸면 새로 만들어진다
  workspace = {
    name = "ticket-dr-azure-monitor"
    tags = {
      Environment = var.env
      Project     = local.project
      Purpose     = "dr-monitoring"
      Service     = "AzureMonitor"
    }
  }

  # AKS 기본 지표(cadvisor · node · kubelet · kube-state-metrics) 수집
  managed_prometheus = {
    endpoint_name = "MSProm-koreacentral-overtheuniverse-ticketse"
    rule_name     = "MSProm-koreacentral-overtheuniverse-ticketservice-dev-aks-main"
    stream        = "Microsoft-PrometheusMetrics"
    destination   = "MonitoringAccount1"
  }

  # 클러스터 안의 Prometheus가 프로브 결과를 작업 영역으로 보낼 때(remote_write) 쓰는 신분
  remote_write = {
    identity_name   = "ticket-dr-probe-writer"
    credential_name = "aks-probes"
    namespace       = "monitoring"
    service_account = "ticket-dr-probe-writer"
    role            = "Monitoring Metrics Publisher"
    tags = {
      Environment = var.env
      Project     = local.project
      Purpose     = "dr-monitoring"
    }
  }

  # 경보 알림 경로 (main-alert.tf)
  alert = {
    action_group_name       = "ticket-ops-alerts"
    action_group_short_name = "ticket-ops"
    logic_app_name          = "la-ticket-dr-jira-notifier"
    tags = {
      Environment = var.env
      Project     = local.project
      Purpose     = "ops-alert"
    }
  }
}
