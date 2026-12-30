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

      pod_cidr       = var.aks_pod_cidr
      service_cidr   = "192.168.128.0/17"
      dns_service_ip = "192.168.128.10"

      load_balancer_sku = "standard"
      outbound_type     = "userAssignedNATGateway"
    }
  }

  # bootstrap-argocd/values/argocd-apps.yaml 의 agic 설정과 같아야 한다
  agic = {
    namespace       = "kube-system"
    service_account = "ingress-appgw-deployment"
  }

  log_analytics = {
    name              = "main"
    sku               = "PerGB2018"
    retention_in_days = var.log_analytics_retention_days

    # Container Insights 기본 수집 묶음(KubePodInventory · ContainerLogV2 · Perf · KubeEvents …)
    streams = ["Microsoft-ContainerInsights-Group-Default"]
  }
}
