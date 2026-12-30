resource "azurerm_resource_group" "this" {
  name     = "${local.namespace}-rg-${local.resource_group.name}"
  location = local.location

  tags = local.tags
}

# 레지스트리 하나에 앱마다 저장소({login_server}/{앱})
resource "azurerm_container_registry" "this" {
  name                = local.acr.name
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location

  sku           = local.acr.sku
  admin_enabled = local.acr.admin_enabled

  tags = merge(local.tags, {
    Name = "${local.namespace}-acr"
  })

  # 앱 이미지가 들어 있다. 지우면 AKS가 이미지를 받지 못하고 core의 plan도 실패한다
  lifecycle {
    prevent_destroy = true
  }
}

resource "azurerm_container_registry_task" "purge" {
  count = local.acr.purge.enabled ? 1 : 0

  name                  = "purge"
  container_registry_id = azurerm_container_registry.this.id

  platform {
    os = "Linux"
  }

  encoded_step {
    task_content = base64encode(yamlencode({
      version = "v1.1.0"
      steps = [{
        cmd                             = "acr purge ${join(" ", [for app in local.apps : "--filter '${app}:.*'"])} --keep ${local.acr.purge.keep_image_count} --ago 0d --untagged"
        disableWorkingDirectoryOverride = true
        timeout                         = 3600
      }]
    }))
  }

  timer_trigger {
    name     = "daily"
    schedule = local.acr.purge.schedule
    enabled  = true
  }

  tags = local.tags
}
