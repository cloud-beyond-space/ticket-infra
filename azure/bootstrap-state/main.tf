resource "azurerm_resource_group" "this" {
  name     = "${local.namespace}-rg-${local.resource_group.name}"
  location = local.location

  tags = local.tags
}

resource "azurerm_storage_account" "this" {
  name                = local.storage_account.name
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location

  account_tier             = local.storage_account.account_tier
  account_replication_type = local.storage_account.account_replication_type

  # S3 public access block에 대응한다
  allow_nested_items_to_be_public = false
  https_traffic_only_enabled      = true
  min_tls_version                 = "TLS1_2"

  blob_properties {
    versioning_enabled = local.storage_account.versioning_enabled

    delete_retention_policy {
      days = local.storage_account.delete_retention_days
    }

    container_delete_retention_policy {
      days = local.storage_account.delete_retention_days
    }
  }

  tags = merge(local.tags, {
    Name = "${local.namespace}-st-${local.resource_group.name}"
  })

  lifecycle {
    prevent_destroy = true
  }
}

resource "azurerm_storage_container" "this" {
  name                  = local.container.name
  storage_account_id    = azurerm_storage_account.this.id
  container_access_type = "private"
}
