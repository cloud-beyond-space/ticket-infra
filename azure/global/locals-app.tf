locals {
  app = {
    # core의 이름 규칙(core/locals.tf 의 namespace)과 같아야 한다
    resource_group_name = "${local.namespace}-dev-rg-core"
    location            = "koreacentral"

    tags = merge(local.tags, { Environment = "dev" })

    # 키 = 쓰는 곳, 값 = 관리 ID 이름. core 등은 이 이름으로 찾는다
    identities = {
      backend             = "${local.namespace}-dev-id-backend"
      mysql_longterm_data = "${local.namespace}-dev-id-mysql-longterm-data"
      appgw               = "${local.namespace}-dev-id-appgw"
      func                = "${local.namespace}-dev-id-func"
      aks_cluster         = "${local.namespace}-dev-id-aks-cluster"
      aks_kubelet         = "${local.namespace}-dev-id-aks-kubelet"
      agic                = "${local.namespace}-dev-id-agic"
      probe_writer        = "ticket-dr-probe-writer"
      dr_control_plane    = "${local.namespace}-dev-id-dr-control-plane"
    }

    # DR 실행 VM(azure/dr-control-plane)의 리소스 그룹. VM은 그 스택이 만들고, 여기서는 그룹과 권한만 만든다
    dr_resource_group_name = "${local.namespace}-dev-rg-dr-ops"

    # 관리자가 core 리소스 그룹에 받는 역할
    admin_roles = [
      "Key Vault Secrets Officer",
      "Azure Kubernetes Service RBAC Cluster Admin",
      "Azure Kubernetes Service Cluster User Role",
    ]
  }

  # 대상 리소스가 core보다 오래 남으면 그 리소스에만, core가 만드는 것이면 core 리소스 그룹에 준다
  app_roles = {
    # DB 비밀번호 등 앱 비밀을 읽는다
    "backend/key-vault" = { identity = "backend", role = "Key Vault Secrets User", scope = azurerm_resource_group.core.id }

    # 주간 덤프: MySQL 관리자 비밀번호를 읽고, 덤프 컨테이너에만 쓴다
    "mysql_longterm_data/key-vault" = { identity = "mysql_longterm_data", role = "Key Vault Secrets User", scope = azurerm_resource_group.core.id }
    "mysql_longterm_data/blob" = {
      identity = "mysql_longterm_data"
      role     = "Storage Blob Data Contributor"
      scope    = "${data.azurerm_storage_account.mysql_longterm_data.id}/blobServices/default/containers/mysql-longterm-data"
    }

    # HTTPS 인증서를 읽는다
    "appgw/cert-vault" = { identity = "appgw", role = "Key Vault Secrets User", scope = data.azurerm_key_vault.cert.id }

    # 장애 전환 함수: 런타임 저장소 · MySQL 관리자 비밀번호 · 메일 발송
    "func/storage"   = { identity = "func", role = "Storage Blob Data Owner", scope = azurerm_resource_group.core.id }
    "func/key-vault" = { identity = "func", role = "Key Vault Secrets User", scope = azurerm_resource_group.core.id }
    "func/email"     = { identity = "func", role = "Communication and Email Service Owner", scope = azurerm_resource_group.core.id }

    # 노드 서브넷 연결 · NAT 게이트웨이 아웃바운드 · 내부 로드밸런서, 노드에 kubelet ID 할당
    "aks_cluster/network" = { identity = "aks_cluster", role = "Network Contributor", scope = azurerm_resource_group.core.id }
    "aks_cluster/kubelet" = { identity = "aks_cluster", role = "Managed Identity Operator", scope = azurerm_user_assigned_identity.app["aks_kubelet"].id }

    # 노드가 이미지를 받는다
    "aks_kubelet/acr" = { identity = "aks_kubelet", role = "AcrPull", scope = data.azurerm_container_registry.shared.id }

    # Ingress를 Application Gateway 규칙으로 바꾼다. 게이트웨이를 다시 쓸 때 거기 붙은 ID를 다룰 권한도 필요하다
    "agic/network"        = { identity = "agic", role = "Network Contributor", scope = azurerm_resource_group.core.id }
    "agic/reader"         = { identity = "agic", role = "Reader", scope = azurerm_resource_group.core.id }
    "agic/appgw-identity" = { identity = "agic", role = "Managed Identity Operator", scope = azurerm_user_assigned_identity.app["appgw"].id }

    # 프로브 지표를 보낸다. 수집 규칙은 Azure가 만드는 별도 리소스 그룹(MA_...)에 생겨서 구독 범위로 준다(지표 쓰기만 되는 역할)
    "probe_writer/metrics" = { identity = "probe_writer", role = "Monitoring Metrics Publisher", scope = data.azurerm_subscription.current.id }

    # DR 실행 VM: 지표 · 로그 조회, MySQL 관리자 비밀번호 읽기와 복귀용 복제 계정 비밀번호 만들기 · 지우기, DR 스위치 파일 바꾸기
    #   MySQL · AKS · App Gateway 조작은 main-dr-control-plane.tf 의 사용자 지정 역할로 준다
    #   AKS ticketing 네임스페이스 권한은 AKS를 다시 만들면 없어져서 dr/control-plane/aks-rbac.yaml 로 준다
    "dr_control_plane/monitoring" = { identity = "dr_control_plane", role = "Monitoring Reader", scope = azurerm_resource_group.core.id }
    "dr_control_plane/key-vault"  = { identity = "dr_control_plane", role = "Key Vault Secrets Officer", scope = azurerm_resource_group.core.id }
    "dr_control_plane/switch" = {
      identity = "dr_control_plane"
      role     = "Storage Blob Data Contributor"
      scope    = "${data.azurerm_storage_account.dr_switch.id}/blobServices/default/containers/$web"
    }
  }
}
