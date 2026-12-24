# 환경과 상관없이 하나만 둔다. core(환경)를 지워도 남는다
resource "azurerm_resource_group" "this" {
  name     = "${local.namespace}-rg-${local.resource_group.name}"
  location = local.location

  tags = local.tags

  lifecycle {
    prevent_destroy = true
  }
}

# MySQL 장기 보관(매주 mysqldump, 5년)
# 단기 복구(7일, 특정 시점 복구)는 MySQL Flexible Server 자동 백업이 맡는다. 여기 파일은 장애 복구용이 아니다
# 덤프를 만들어 올리는 작업(AKS CronJob) · 그 관리 ID의 쓰기 권한 · Private Endpoint는 core 쪽에서 붙인다
resource "azurerm_storage_account" "data" {
  name                = local.data.name
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location

  account_tier             = local.data.account_tier
  account_replication_type = local.data.account_replication_type

  allow_nested_items_to_be_public = false
  https_traffic_only_enabled      = true
  min_tls_version                 = "TLS1_2"

  # 구매자 정보가 들어 있다. 키 · SAS 대신 Entra ID로만, Private Endpoint로만 접근한다
  shared_access_key_enabled       = false
  default_to_oauth_authentication = true
  public_network_access_enabled   = false

  blob_properties {
    delete_retention_policy {
      days = local.data.delete_retention_days
    }

    container_delete_retention_policy {
      days = local.data.delete_retention_days
    }
  }

  tags = merge(local.tags, {
    Name = local.data.name
  })

  lifecycle {
    prevent_destroy = true
  }
}

resource "azurerm_storage_container" "data" {
  name                  = local.data.container
  storage_account_id    = azurerm_storage_account.data.id
  container_access_type = "private"

  lifecycle {
    prevent_destroy = true
  }
}

# 오래된 덤프를 저렴한 등급으로 옮기고 5년이 지나면 지운다. 하루에 한 번 Azure가 실행한다
resource "azurerm_storage_management_policy" "data" {
  storage_account_id = azurerm_storage_account.data.id

  rule {
    name    = "mysql-data-retention"
    enabled = true

    filters {
      blob_types   = ["blockBlob"]
      prefix_match = ["${azurerm_storage_container.data.name}/"]
    }

    actions {
      base_blob {
        tier_to_cold_after_days_since_creation_greater_than = local.data.cold_after_days
        delete_after_days_since_creation_greater_than       = local.data.retention_days
      }
    }
  }
}

# 포털 · CLI에서 계정 · 컨테이너를 실수로 지우는 것을 막는다. 안의 덤프 파일을 올리고 지우는 것은 막지 않는다
resource "azurerm_management_lock" "data" {
  name       = "do-not-delete"
  scope      = azurerm_storage_account.data.id
  lock_level = "CanNotDelete"
  notes      = "MySQL 장기 보관. core(환경)를 지워도 남긴다"

  depends_on = [azurerm_storage_container.data, azurerm_storage_management_policy.data]
}
