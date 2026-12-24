locals {
  namespace = var.namespace
  tags      = var.tags

  resource_group_name = var.resource_group_name
  location            = var.location

  tenant_id = data.azurerm_client_config.current.tenant_id

  aks = {
    name = "main"

    version  = var.aks_version
    sku_tier = var.aks_sku_tier

    monitor_metrics = { enabled = var.aks_monitor_metrics_enabled }

    # AKS가 VM Scale Set · 디스크 · 로드밸런서 · 공용 IP를 만드는 Resource Group
    node_resource_group = "${local.namespace}-rg-aks-nodes"

    # 크기 · 노드 수 · 영역은 환경별로 env.{env}.tfvars 의 infra_aks_node_pool 에서 받는다
    # system: CoreDNS · AGIC · Argo CD 등 클러스터 구성 요소 (B 시리즈 불가)
    # user  : 앱 Pod (frontend · backend). 대기 중 1대, 전환 시 오토스케일러가 늘린다
    node_pool = {
      for k, v in var.aks_node_pool : k => merge(v, {
        subnet_id = var.aks_subnet_id[k]
        labels    = { "workload" = k }
      })
    }

    # API Server VNet Integration: API 서버가 위임된 서브넷에 내부 IP를 받아 노드와 사설로 통신한다
    api_server_subnet_id = var.aks_subnet_id["apiserver"]

    network_profile = {
      network_plugin      = "azure"
      network_plugin_mode = "overlay"
      network_policy      = "azure"

      pod_cidr       = "192.168.0.0/17"
      service_cidr   = "192.168.128.0/17"
      dns_service_ip = "192.168.128.10"

      load_balancer_sku = "standard"
      outbound_type     = "userAssignedNATGateway"
    }

    access_admin = {
      object_ids = var.aks_admin_object_ids

      role_definition_names = [
        "Azure Kubernetes Service RBAC Cluster Admin",
        "Azure Kubernetes Service Cluster User Role",
      ]
    }
  }

  # 사용자 할당 관리 ID(Managed Identity)를 사용한다
  identity = {
    principal_type = "ServicePrincipal"

    aks_cluster = {
      name                 = "aks-cluster"
      role_definition_name = ["Network Contributor", "Managed Identity Operator"]
    }

    aks_kubelet = {
      name                 = "aks-kubelet"
      role_definition_name = "AcrPull"
    }

    # AGIC 애드온 ID가 Application Gateway를 갱신하려면 필요한 권한
    agic = {
      appgw          = "Contributor"
      appgw_identity = "Managed Identity Operator"
      rg             = "Reader"
      subnet         = "Network Contributor"
    }
  }

  log_analytics = {
    name              = "main"
    sku               = "PerGB2018"
    retention_in_days = var.log_analytics_retention_days

    # Container Insights 기본 수집 묶음(KubePodInventory · ContainerLogV2 · Perf · KubeEvents …)
    streams = ["Microsoft-ContainerInsights-Group-Default"]
  }
}
