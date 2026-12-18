locals {
  namespace  = var.namespace
  short_name = var.short_name
  tags       = var.tags

  resource_group_name = var.resource_group_name
  location            = var.location

  tenant_id = data.azurerm_client_config.current.tenant_id

  # 전역 고유 이름: Key Vault 3~24자, Storage 3~24자 소문자 · 숫자만
  key_vault = {
    name     = "kv-${local.short_name}"
    sku_name = "standard"

    soft_delete_retention_days = 7
    purge_protection_enabled   = var.key_vault_purge_protection_enabled

    allowed_ips = var.key_vault_allowed_ips

    # terraform 실행 주체 · 관리자가 비밀을 쓰고 읽는다
    admin_role = "Key Vault Secrets Officer"
  }

  mysql = {
    name    = "${local.short_name}-mysql"
    version = "8.4" # 앱(RDS)과 같은 버전

    sku_name              = var.mysql.sku_name
    storage_size_gb       = var.mysql.storage_size_gb
    backup_retention_days = var.mysql.backup_retention_days
    zone                  = var.mysql.zone
    high_availability     = var.mysql.high_availability

    administrator_login = "mysqladmin"
    database            = "ticketing"

    # gtid_mode 목표값(enforce_gtid_consistency는 항상 ON)
    gtid = "ON"
  }

  # Azure Managed Redis. 앱의 Lua 스크립트가 여러 키(queue:{id}:waiting · active · seq …)를 한 번에 다루므로
  # 키가 다른 해시 슬롯에 있어도 되는 NoCluster 정책을 쓴다(25GB 이하 SKU만 가능)
  redis = {
    name = "${local.short_name}-redis"

    sku_name                  = var.redis.sku_name
    high_availability_enabled = var.redis.high_availability_enabled

    clustering_policy = "NoCluster"
    eviction_policy   = "NoEviction" # 대기열 · 좌석 선점 키가 메모리 부족으로 지워지지 않게 한다

    # 앱은 비밀번호(액세스 키)로 접속한다(REDIS_PASSWORD)
    access_keys_authentication_enabled = true
  }

  storage = {
    name = replace("st${local.short_name}", "-", "")

    account_tier             = "Standard"
    account_replication_type = "LRS"

    containers = ["assets", "func-deploy"]
  }

  # Key Vault에 넣는 비밀. 이름이 곧 SecretProviderClass의 objectName이다
  # db-owner · db-app 계정은 클러스터 안의 초기화 Job이 mysqladmin으로 만든다(rds-init-users.sh와 같은 역할)
  password = {
    mysql-admin-password = 32
    db-owner-password    = 32
    db-app-password      = 32
  }

  # backend Pod (namespace ticketing, ServiceAccount backend)가 Key Vault 비밀을 읽는다
  backend = {
    namespace       = "ticketing"
    service_account = "backend"
    role            = "Key Vault Secrets User"
  }

  private_endpoint = {
    key_vault = { subresource = "vault" }
    redis     = { subresource = "redisEnterprise" }
    blob      = { subresource = "blob" }
  }
}
