#
# DR 평소 백업 (DR 팀 추가)
#   RDS 논리 덤프를 15분마다 Azure Blob 비공개 컨테이너에 둔다. 모든 전략(웜 · 파일럿 · 백업)에서 평소 켜 둔다
#   - 복제는 백업이 아니다: 잘못된 DELETE 도 1초 안에 Azure로 넘어간다. 되돌릴 시점의 사본이 따로 있어야 한다
#   - RDS 자동 백업은 같은 리전 안이라 서울 리전 장애 때 꺼낼 수 없다
#   - 백업 전략 실험은 이 덤프로 Azure MySQL을 복원한다(RPO = 덤프 간격)
#
# 덤프 작업은 EKS CronJob(dr/backup/)이고, 키 없이 쓴다
#   EKS 서비스 계정 토큰 → (페더레이션 자격 증명) → 이 관리 ID → Storage Blob Data Contributor(컨테이너 한정)
#
# 공개 범위: 스위치 스토리지(공개 정적 웹사이트)와 계정을 나눈다. 여기는 회원 · 예매 데이터라 비공개, 허용 IP만

resource "random_string" "suffix" {
  length  = 4
  lower   = true
  upper   = false
  numeric = true
  special = false
}

data "azurerm_client_config" "current" {}

resource "azurerm_resource_group" "this" {
  name     = "${local.namespace}-rg-dr-backup"
  location = local.location
  tags     = local.tags
}

resource "azurerm_storage_account" "this" {
  name                     = "stotudrbk${var.env}${random_string.suffix.result}"
  resource_group_name      = azurerm_resource_group.this.name
  location                 = azurerm_resource_group.this.location
  account_kind             = "StorageV2"
  account_tier             = "Standard"
  account_replication_type = "LRS"

  https_traffic_only_enabled      = true
  min_tls_version                 = "TLS1_2"
  allow_nested_items_to_be_public = false
  shared_access_key_enabled       = false # 키 · SAS 없이 Entra ID 로만

  blob_properties {
    delete_retention_policy {
      days = var.retention.soft_delete
    }
    container_delete_retention_policy {
      days = var.retention.soft_delete
    }
  }

  network_rules {
    default_action = "Deny"
    ip_rules       = [for ip in var.allowed_ips : trimsuffix(ip, "/32")]
    bypass         = ["AzureServices"]
  }

  tags = local.tags
}

resource "azurerm_storage_container" "dumps" {
  name                  = local.container
  storage_account_id    = azurerm_storage_account.this.id
  container_access_type = "private"
}

# 오래된 덤프 자동 삭제
resource "azurerm_storage_management_policy" "this" {
  storage_account_id = azurerm_storage_account.this.id

  rule {
    name    = "every-15m"
    enabled = true
    filters {
      blob_types   = ["blockBlob"]
      prefix_match = ["${local.container}/15m/"]
    }
    actions {
      base_blob {
        delete_after_days_since_creation_greater_than = var.retention.every_15m_days
      }
    }
  }

  rule {
    name    = "daily"
    enabled = true
    filters {
      blob_types   = ["blockBlob"]
      prefix_match = ["${local.container}/daily/"]
    }
    actions {
      base_blob {
        delete_after_days_since_creation_greater_than = var.retention.daily_days
      }
    }
  }
}

# EKS 덤프 작업이 쓰는 관리 ID
resource "azurerm_user_assigned_identity" "dump" {
  name                = "${local.namespace}-id-dr-dump"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  tags                = local.tags
}

resource "azurerm_federated_identity_credential" "eks" {
  name                = "eks-${local.k8s.namespace}-${local.k8s.service_account}"
  resource_group_name = azurerm_resource_group.this.name
  parent_id           = azurerm_user_assigned_identity.dump.id
  issuer              = var.eks_oidc_issuer_url
  subject             = "system:serviceaccount:${local.k8s.namespace}:${local.k8s.service_account}"
  audience            = ["api://AzureADTokenExchange"]
}

# 덤프 작업: 이 컨테이너에만 쓰기
resource "azurerm_role_assignment" "dump_writer" {
  scope                = azurerm_storage_container.dumps.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azurerm_user_assigned_identity.dump.principal_id
}

# apply 하는 사람(운영자): 덤프 목록 확인 · 복원 때 읽기
resource "azurerm_role_assignment" "operator_reader" {
  scope                = azurerm_storage_account.this.id
  role_definition_name = "Storage Blob Data Reader"
  principal_id         = data.azurerm_client_config.current.object_id
}
