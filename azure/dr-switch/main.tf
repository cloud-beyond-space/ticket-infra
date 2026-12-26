#
# DR 스위치 (DR 팀 추가)
#   Route 53이 읽는 텍스트 파일 하나(aws-allowed.txt, 내용 ALLOW 또는 DENY)를 두는 공개 정적 웹사이트다.
#   AWS가 죽어 있어도 바꿀 수 있도록 AWS 밖(Azure)에 둔다. 백업 · 데이터용 스토리지와 섞지 않는다(공개 범위가 다르다).
#   aws/50-edge 의 dr_switch.host 에 output web_host 를 넣으면 주 레코드가 "AWS 원본 그리고 스위치 ALLOW"로 바뀐다
#
# 바꾸는 법(apply 하지 않는다)
#   echo -n DENY > /tmp/aws-allowed.txt
#   az storage blob upload --account-name <account> -c '$web' -n aws-allowed.txt -f /tmp/aws-allowed.txt \
#     --content-type text/plain --overwrite --auth-mode login

resource "random_string" "suffix" {
  length  = 4
  lower   = true
  upper   = false
  numeric = true
  special = false
}

data "azurerm_client_config" "current" {}

resource "azurerm_resource_group" "this" {
  name     = "${local.namespace}-rg-dr"
  location = local.location
  tags     = local.tags
}

resource "azurerm_storage_account" "this" {
  name                     = "stotudrsw${var.env}${random_string.suffix.result}" # 24자 이하 소문자 · 숫자
  resource_group_name      = azurerm_resource_group.this.name
  location                 = azurerm_resource_group.this.location
  account_kind             = "StorageV2"
  account_tier             = "Standard"
  account_replication_type = "LRS"

  https_traffic_only_enabled      = true
  min_tls_version                 = "TLS1_2"
  public_network_access_enabled   = true  # Route 53 상태 확인이 인터넷에서 읽는다
  allow_nested_items_to_be_public = false # 컨테이너 공개는 막는다. 정적 웹사이트($web)는 이와 별개로 읽힌다
  shared_access_key_enabled       = false

  tags = local.tags
}

resource "azurerm_storage_account_static_website" "this" {
  storage_account_id = azurerm_storage_account.this.id
  index_document     = local.switch.blob_name
}

# apply 하는 사람이 Blob을 올릴 수 있게 한다(공유 키를 끄므로 필요). 역할이 퍼지기 전이면 첫 apply가 403으로 실패할 수 있다 → 잠시 뒤 다시 apply
resource "azurerm_role_assignment" "uploader" {
  scope                = azurerm_storage_account.this.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = data.azurerm_client_config.current.object_id
}

# 스위치를 바꿀 수 있는 다른 운영자. apply 한 사람만 역할을 가지면 그 계정 없이는 전환(DENY) · 복귀(ALLOW)를 못 한다
resource "azurerm_role_assignment" "operator" {
  for_each = setsubtract(toset(var.operator_object_ids), [data.azurerm_client_config.current.object_id])

  scope                = azurerm_storage_account.this.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = each.value
}

resource "azurerm_storage_blob" "switch" {
  name                   = local.switch.blob_name
  storage_account_name   = azurerm_storage_account.this.name
  storage_container_name = "$web"
  type                   = "Block"
  content_type           = "text/plain"
  source_content         = var.initial_switch

  # 운영 중 값은 az 명령으로 바꾼다. Terraform이 되돌리지 않게 내용 변경은 무시한다
  lifecycle {
    ignore_changes = [source_content, content_md5]
  }

  depends_on = [
    azurerm_storage_account_static_website.this,
    azurerm_role_assignment.uploader,
  ]
}

# DR 점검 페이지. App Gateway 사용자 지정 502 오류 페이지가 이 공개 주소를 가리킨다
# (App Gateway는 공개 HTML 주소를 요구한다. 원본은 저장소의 dr/maintenance/index.html, CloudFront 쪽과 같은 파일)
resource "azurerm_storage_blob" "maintenance" {
  name                   = "maintenance/index.html"
  storage_account_name   = azurerm_storage_account.this.name
  storage_container_name = "$web"
  type                   = "Block"
  source                 = "${path.module}/../../dr/maintenance/index.html"
  content_md5            = filemd5("${path.module}/../../dr/maintenance/index.html")
  content_type           = "text/html; charset=utf-8"
  cache_control          = "no-store"

  depends_on = [azurerm_storage_account_static_website.this, azurerm_role_assignment.uploader]
}
