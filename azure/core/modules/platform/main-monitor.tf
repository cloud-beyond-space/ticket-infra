# AKS 컨테이너 로그 · 메트릭 (Container Insights). AWS CloudWatch Container Insights에 대응한다
resource "azurerm_log_analytics_workspace" "this" {
  name                = "${local.namespace}-log-${local.log_analytics.name}"
  resource_group_name = local.resource_group_name
  location            = local.location

  sku               = local.log_analytics.sku
  retention_in_days = local.log_analytics.retention_in_days

  tags = merge(local.tags, {
    Name = "${local.namespace}-log-${local.log_analytics.name}"
  })
}

# Container Insights(MSI 인증)는 데이터 수집 규칙(DCR)이 있어야 로그를 보낸다
# az aks enable-addons 는 DCR을 자동으로 만들지만 azurerm 의 oms_agent 블록은 만들지 않는다
resource "azurerm_monitor_data_collection_rule" "container_insights" {
  name                = "${local.namespace}-dcr-ci"
  resource_group_name = local.resource_group_name
  location            = local.location

  destinations {
    log_analytics {
      name                  = "ciworkspace"
      workspace_resource_id = azurerm_log_analytics_workspace.this.id
    }
  }

  data_flow {
    streams      = local.log_analytics.streams
    destinations = ["ciworkspace"]
  }

  data_sources {
    extension {
      name           = "ContainerInsightsExtension"
      extension_name = "ContainerInsights"
      streams        = local.log_analytics.streams

      extension_json = jsonencode({
        dataCollectionSettings = {
          interval               = "1m"
          namespaceFilteringMode = "Off"
          enableContainerLogV2   = true
        }
      })
    }
  }

  tags = local.tags
}

resource "azurerm_monitor_data_collection_rule_association" "container_insights" {
  name                    = "ContainerInsightsExtension"
  target_resource_id      = azurerm_kubernetes_cluster.this.id
  data_collection_rule_id = azurerm_monitor_data_collection_rule.container_insights.id
}
