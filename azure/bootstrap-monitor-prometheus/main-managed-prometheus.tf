# 관리형 Prometheus: AKS 기본 지표를 작업 영역으로 보낸다
# 수집 에이전트는 core의 infra_aks_monitor_metrics_enabled 가 켠다
resource "azurerm_monitor_data_collection_endpoint" "prometheus" {
  name                = local.managed_prometheus.endpoint_name
  resource_group_name = local.resource_group_name
  location            = local.location
  kind                = "Linux"
}

resource "azurerm_monitor_data_collection_rule" "prometheus" {
  name                        = local.managed_prometheus.rule_name
  resource_group_name         = local.resource_group_name
  location                    = local.location
  kind                        = "Linux"
  data_collection_endpoint_id = azurerm_monitor_data_collection_endpoint.prometheus.id

  data_sources {
    prometheus_forwarder {
      name    = "PrometheusDataSource"
      streams = [local.managed_prometheus.stream]
    }
  }

  destinations {
    monitor_account {
      name               = local.managed_prometheus.destination
      monitor_account_id = azurerm_monitor_workspace.this.id
    }
  }

  data_flow {
    streams      = [local.managed_prometheus.stream]
    destinations = [local.managed_prometheus.destination]
  }
}

# 클러스터를 새로 만들면 연결이 사라지므로 다시 apply한다
resource "azurerm_monitor_data_collection_rule_association" "prometheus" {
  name                    = "ContainerInsightsMetricsExtension"
  target_resource_id      = data.azurerm_kubernetes_cluster.this.id
  data_collection_rule_id = azurerm_monitor_data_collection_rule.prometheus.id
}
