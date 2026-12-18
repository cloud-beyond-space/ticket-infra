resource "azurerm_user_assigned_identity" "func" {
  name                = "${local.namespace}-id-func"
  resource_group_name = local.resource_group_name
  location            = local.location

  tags = local.tags
}

resource "azurerm_role_assignment" "func_storage" {
  scope                = var.storage.id
  role_definition_name = local.func.storage_role
  principal_id         = azurerm_user_assigned_identity.func.principal_id
  principal_type       = "ServicePrincipal"
}

# Key Vault → Secrets Manager 동기화(7번)에서 비밀 값을 읽는다
resource "azurerm_role_assignment" "func_key_vault" {
  scope                = var.key_vault.id
  role_definition_name = local.sync.key_vault_role
  principal_id         = azurerm_user_assigned_identity.func.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_service_plan" "func" {
  name                = "${local.namespace}-asp-func"
  resource_group_name = local.resource_group_name
  location            = local.location

  os_type  = "Linux"
  sku_name = "FC1" # Flex Consumption

  tags = local.tags
}

resource "azurerm_function_app_flex_consumption" "this" {
  name                = local.func.name
  resource_group_name = local.resource_group_name
  location            = local.location
  service_plan_id     = azurerm_service_plan.func.id

  runtime_name    = local.func.runtime_name
  runtime_version = local.func.runtime_version

  maximum_instance_count = local.func.maximum_instance_count
  instance_memory_in_mb  = local.func.instance_memory_in_mb

  # 배포 패키지를 둘 Blob 컨테이너
  storage_container_type            = "blobContainer"
  storage_container_endpoint        = "${var.storage.blob_endpoint}${local.func.deploy_container}"
  storage_authentication_type       = "UserAssignedIdentity"
  storage_user_assigned_identity_id = azurerm_user_assigned_identity.func.id

  # 아웃바운드를 VNet으로 보낸다(Private Endpoint로 Storage · Key Vault 접근, NAT로 인터넷)
  virtual_network_subnet_id = var.func_subnet_id

  https_only = true

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.func.id]
  }

  app_settings = {
    # 함수 런타임 상태 저장소 (공유 키 없이 관리 ID)
    AzureWebJobsStorage__accountName = var.storage.name
    AzureWebJobsStorage__credential  = "managedidentity"
    AzureWebJobsStorage__clientId    = azurerm_user_assigned_identity.func.client_id

    ACS_ENDPOINT    = "https://${azurerm_communication_service.this.hostname}"
    EMAIL_SENDER    = "DoNotReply@${azurerm_email_communication_service_domain.this.mail_from_sender_domain}"
    AZURE_CLIENT_ID = azurerm_user_assigned_identity.func.client_id

    # Azure → AWS 동기화 함수(KeyVaultToSecretsManager · BlobToS3). AWS 값은 AWS 팀에게 받아 채운다(비어 있으면 함수가 동작하지 않는다)
    KEY_VAULT_URI         = var.key_vault.uri
    STORAGE_BLOB_ENDPOINT = var.storage.blob_endpoint
    AWS_REGION            = var.aws.region
    AWS_ROLE_ARN          = var.aws.role_arn
    AWS_SECRETS_ENDPOINT  = var.aws.secrets_endpoint
    AWS_S3_ENDPOINT       = var.aws.s3_endpoint
    AWS_S3_BUCKET         = var.aws.s3_bucket
    TOKEN_AUDIENCE        = try(azuread_application_identifier_uri.aws[0].identifier_uri, "")
    SYNC_ORIGIN_TAG       = local.sync.origin_tag

    # 동기화 범위. Event Grid 구독 필터(locals.tf 의 sync.subscriptions)와 같은 값이다
    KEYVAULT_SYNC_PREFIX = local.sync.key_vault_prefix
    AWS_SECRET_PREFIX    = local.sync.aws_secret_prefix
    BLOB_SYNC_CONTAINER  = local.sync.blob_container
    BLOB_SYNC_DELETE     = tostring(local.sync.blob_delete_enabled)

    # 자동 장애 전환 함수(Failover). 기본은 dry-run 이고, 허용 토픽이 비어 있으면 모든 요청을 거부한다
    FAILOVER_DRY_RUN         = tostring(var.failover.dry_run)
    FAILOVER_SNS_TOPIC_ARNS  = join(",", var.failover.sns_topic_arns)
    FAILOVER_ALARM_NAMES     = join(",", var.failover.alarm_names)
    FAILOVER_STATE_CONTAINER = "failover-state"
    MYSQL_HOST               = var.mysql.host
    MYSQL_ADMIN_USER         = var.mysql.admin
    AKS_API_SERVER           = "https://${var.aks.fqdn}:443"
    AKS_CA_CERT_BASE64       = var.aks.cluster_ca_certificate
    ARGOCD_APPLICATION       = "ticketing"
    ARGOCD_ROOT_APPLICATION  = "root"
    ARGOCD_STANDBY_PATH      = "k8s/overlays/aks-standby"
    ARGOCD_ACTIVE_PATH       = "k8s/overlays/aks"
  }

  site_config {}

  tags = local.tags

  depends_on = [azurerm_role_assignment.func_storage]
}
