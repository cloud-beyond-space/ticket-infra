output "func" {
  value = {
    name             = azurerm_function_app_flex_consumption.this.name
    default_hostname = azurerm_function_app_flex_consumption.this.default_hostname
  }
}

output "email" {
  value = {
    acs_endpoint = "https://${azurerm_communication_service.this.hostname}"
    sender       = "DoNotReply@${azurerm_email_communication_service_domain.this.mail_from_sender_domain}"
  }
}

output "eventgrid_system_topic_id" {
  value = azurerm_eventgrid_system_topic.this["storage"].id
}

output "eventgrid" {
  value = {
    system_topic_ids      = { for k, v in azurerm_eventgrid_system_topic.this : k => v.id }
    subscriptions         = keys(azurerm_eventgrid_system_topic_event_subscription.this)
    dead_letter_container = azurerm_storage_container.dead_letter.name
  }
}

# AWS Lambda가 맞춰야 하는 동기화 약속(비밀 아님). functions/README.md 의 되돌이 방지 약속 참고
output "sync" {
  value = {
    origin_key          = local.sync.origin_tag # 출처 표시 키. 값은 aws · azure
    key_vault_prefix    = local.sync.key_vault_prefix
    aws_secret_prefix   = local.sync.aws_secret_prefix
    blob_container      = local.sync.blob_container
    blob_delete_enabled = local.sync.blob_delete_enabled
  }
}

# 함수의 관리 ID. principal_id가 AWS 역할 신뢰 정책의 sub 조건 값이다
output "func_identity" {
  value = {
    principal_id = azurerm_user_assigned_identity.func.principal_id
    client_id    = azurerm_user_assigned_identity.func.client_id
  }
}

# AWS 팀에 전달한다(IAM OIDC provider · 역할 신뢰 정책). 비밀이 아니다
#   issuer   : OIDC provider URL. 토큰 iss 클레임과 끝의 / 까지 같다
#   audience : OIDC provider의 Audience(client ID), 신뢰 정책 aud 조건. aws_federation.enabled = false 면 null
#   subject  : 신뢰 정책 sub 조건(함수 관리 ID의 object id)
output "aws_federation" {
  value = {
    tenant_id          = local.tenant_id
    issuer             = local.aws_federation.issuer
    audience           = one(azuread_application_identifier_uri.aws[*].identifier_uri)
    subject            = azurerm_user_assigned_identity.func.principal_id
    oidc_provider_path = "sts.windows.net/${local.tenant_id}/" # arn:aws:iam::{계정}:oidc-provider/ 뒤에 붙는 값 · 조건 키 접두사
    app_client_id      = one(azuread_application.aws[*].client_id)
  }
}
