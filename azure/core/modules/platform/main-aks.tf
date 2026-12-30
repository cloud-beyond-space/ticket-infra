# 보안 검사 예외: API 서버에 접속 IP 제한이 없다. GitHub 러너와 팀원 PC의 IP가 계속 바뀐다
#   로컬 계정을 꺼서 Entra ID 로그인과 Azure RBAC 역할이 있어야 접속된다
#   클러스터를 띄운 뒤 DR 담당과 정해 허용 IP 목록(자동 등록)을 넣는다
#trivy:ignore:AZU-0041
resource "azurerm_kubernetes_cluster" "this" {
  name                = "${local.namespace}-aks-${local.aks.name}"
  resource_group_name = local.resource_group_name
  location            = local.location

  dns_prefix          = "${local.namespace}-aks"
  node_resource_group = local.aks.node_resource_group

  kubernetes_version = local.aks.version
  sku_tier           = local.aks.sku_tier

  # Pod가 관리 ID로 Azure 리소스(Blob · Key Vault 등)에 접근할 수 있게 한다 (EKS Pod Identity · IRSA)
  oidc_issuer_enabled       = true
  workload_identity_enabled = true

  #
  # 인증 · 인가: Entra ID + Azure RBAC. 클러스터를 생성한 주체에게 자동으로 관리자 권한을 주지 않는다
  #
  local_account_disabled            = true
  role_based_access_control_enabled = true

  azure_active_directory_role_based_access_control {
    tenant_id          = local.tenant_id
    azure_rbac_enabled = true
  }

  identity {
    type         = "UserAssigned"
    identity_ids = [var.identity["aks_cluster"].id]
  }

  kubelet_identity {
    client_id                 = var.identity["aks_kubelet"].client_id
    object_id                 = var.identity["aks_kubelet"].principal_id
    user_assigned_identity_id = var.identity["aks_kubelet"].id
  }

  #
  # compute
  #
  default_node_pool {
    name    = "system"
    vm_size = local.aks.node_pool.system.vm_size
    zones   = local.aks.node_pool.system.zones

    vnet_subnet_id = local.aks.node_pool.system.subnet_id
    node_labels    = local.aks.node_pool.system.labels

    auto_scaling_enabled = true
    min_count            = local.aks.node_pool.system.min_count
    max_count            = local.aks.node_pool.system.max_count

    # vm_size 등을 바꿀 때 노드 풀을 임시 풀로 교체한다
    temporary_name_for_rotation = "systemtmp"

    upgrade_settings {
      max_surge = local.aks.node_pool.system.max_surge
    }

    tags = local.tags
  }

  # 노드 자동 프로비저닝(NAP, Karpenter 기반)은 쓰지 않는다. Azure 기본값과 같다
  # provider에서는 선택 항목이지만, VS Code Terraform 확장이 필수로 잘못 표시해서 명시한다
  node_provisioning_profile {
    mode               = "Manual"
    default_node_pools = "Auto"
  }

  # API 서버를 위임된 서브넷에 붙인다. 공용 엔드포인트는 유지된다(kubectl · CI 접속)
  api_server_access_profile {
    subnet_id                           = local.aks.api_server_subnet_id
    virtual_network_integration_enabled = true
  }

  #
  # network
  #
  network_profile {
    network_plugin      = local.aks.network_profile.network_plugin
    network_plugin_mode = local.aks.network_profile.network_plugin_mode
    network_policy      = local.aks.network_profile.network_policy

    pod_cidr       = local.aks.network_profile.pod_cidr
    service_cidr   = local.aks.network_profile.service_cidr
    dns_service_ip = local.aks.network_profile.dns_service_ip

    load_balancer_sku = local.aks.network_profile.load_balancer_sku
    outbound_type     = local.aks.network_profile.outbound_type
  }

  # Key Vault의 비밀을 Pod에 파일 · Secret으로 붙인다 (Secrets Store CSI Driver, AWS Secrets Manager CSI에 대응)
  key_vault_secrets_provider {
    secret_rotation_enabled = true
  }

  # Container Insights
  oms_agent {
    log_analytics_workspace_id      = azurerm_log_analytics_workspace.this.id
    msi_auth_for_monitoring_enabled = true
  }

  # 관리형 Prometheus 수집 에이전트. 보낼 곳(작업 영역 · 수집 규칙)은 prometheus 스택이 만든다
  dynamic "monitor_metrics" {
    for_each = local.aks.monitor_metrics.enabled ? [1] : []
    content {}
  }

  #
  # storage: Azure Disk · Azure Files CSI 드라이버 (EKS Auto Mode block_storage에 대응)
  #
  storage_profile {
    disk_driver_enabled         = true
    file_driver_enabled         = true
    snapshot_controller_enabled = true
  }

  tags = merge(local.tags, {
    Name = "${local.namespace}-aks-${local.aks.name}"
  })

  lifecycle {
    # 노드 수는 클러스터 오토스케일러가 바꾼다
    ignore_changes = [default_node_pool[0].node_count]
  }
}
