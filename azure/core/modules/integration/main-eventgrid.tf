# Event Grid: Storage · Key Vault 변경을 함수로 보낸다(Azure → AWS 동기화). 구성은 locals.tf 의 eventgrid · sync 참고
# 만드는 순서
#   1. event_subscription.enabled = false 로 apply 한다(시스템 토픽 · 데드레터 컨테이너 · 역할까지 생긴다)
#   2. 함수 코드를 배포한다(KeyVaultToSecretsManager · BlobToS3). 구독은 대상 함수가 실제로 있어야 만들어진다
#   3. event_subscription.enabled = true 로 다시 apply 한다

resource "azurerm_eventgrid_system_topic" "this" {
  for_each = local.eventgrid

  name                = "${local.namespace}-egst-${each.key}"
  resource_group_name = local.resource_group_name
  location            = local.location

  source_resource_id = each.value.source_id
  topic_type         = each.value.topic_type

  # 데드레터 컨테이너에 쓸 때 쓰는 ID(Storage 공유 키가 꺼져 있어 키로는 쓸 수 없다)
  identity {
    type = "SystemAssigned"
  }

  tags = local.tags
}

moved {
  from = azurerm_eventgrid_system_topic.storage
  to   = azurerm_eventgrid_system_topic.this["storage"]
}

# 컨테이너는 ARM API로 만든다(data 모듈과 같은 방식)
resource "azurerm_storage_container" "dead_letter" {
  name                  = local.sync.dead_letter.container
  storage_account_id    = var.storage.id
  container_access_type = "private"
}

resource "azurerm_role_assignment" "eventgrid_dead_letter" {
  for_each = local.eventgrid

  scope                = azurerm_storage_container.dead_letter.id
  role_definition_name = local.sync.dead_letter.role
  principal_id         = azurerm_eventgrid_system_topic.this[each.key].identity[0].principal_id
  principal_type       = "ServicePrincipal"
}

# 함수(Event Grid 트리거)로 전달한다. 전달 인증은 Event Grid가 함수 키를 직접 가져와 처리하므로 delivery_identity를 쓰지 않는다
# (delivery_identity는 Service Bus · Event Hubs · Storage Queue 대상에만 쓴다)
# 데드레터는 시스템 토픽의 관리 ID로 쓴다
# 확인 필요: Event Grid는 Private Endpoint로 전달하지 못하고 Storage 공용 엔드포인트로 쓴다. Storage가 공용 접근을
#   완전히 끈 상태(public_network_access_enabled = false)여도 신뢰할 수 있는 서비스(Microsoft.EventGrid/systemTopics) 예외로
#   들어오는지 문서에서 확인하지 못했다. 안 되면 data 모듈 Storage를 "선택한 네트워크 + bypass AzureServices"로 바꾸거나
#   시스템 토픽을 리소스 인스턴스 규칙(private_link_access)에 넣어야 한다. 구독을 켠 뒤 데드레터가 쌓이는지 실제로 본다
resource "azurerm_eventgrid_system_topic_event_subscription" "this" {
  for_each = var.event_subscription.enabled ? local.sync.subscriptions : {}

  name                = each.key
  resource_group_name = local.resource_group_name
  system_topic        = azurerm_eventgrid_system_topic.this[each.value.topic].name

  event_delivery_schema = local.sync.delivery_schema
  included_event_types  = each.value.event_types

  azure_function_endpoint {
    function_id = "${azurerm_function_app_flex_consumption.this.id}/functions/${each.value.function}"
  }

  dynamic "advanced_filter" {
    for_each = length(each.value.subjects) > 0 ? [each.value.subjects] : []

    content {
      string_begins_with {
        key    = "subject"
        values = advanced_filter.value
      }
    }
  }

  retry_policy {
    max_delivery_attempts = local.sync.retry.max_delivery_attempts
    event_time_to_live    = local.sync.retry.event_time_to_live
  }

  storage_blob_dead_letter_destination {
    storage_account_id          = var.storage.id
    storage_blob_container_name = azurerm_storage_container.dead_letter.name
  }

  dead_letter_identity {
    type = "SystemAssigned"
  }

  depends_on = [azurerm_role_assignment.eventgrid_dead_letter]
}
