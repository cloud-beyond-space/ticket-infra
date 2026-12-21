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

    # 서버 파라미터(main-mysql.tf 의 azurerm_mysql_flexible_server_configuration). 모두 동적 파라미터라 재시작이 없다
    # lower_case_table_names 는 여기에 넣지 않는다: 8.0+ 는 서버를 만들 때만 정할 수 있고 azurerm 서버 리소스에 인자가 없다
    #   Azure 기본값은 1 이고 복제하려면 양쪽이 같아야 하므로 RDS 파라미터 그룹을 1 로 맞춘다(RDS 기본값은 0, 인스턴스 생성 때만 지정 가능)
    parameters = {
      # GIPK: 기본 ON. PK 없는 테이블에 my_row_id 를 몰래 붙여 원본(RDS)과 테이블 구조가 달라지고 data-in 복제가 깨진다(오류 1068 · 1075)
      sql_generate_invisible_primary_key = "OFF"

      # binlog 보관 시간(초). Azure 기본 0 = 읽는 쪽이 없으면 바로 지움
      # 페일백 때 Azure → RDS 로 거꾸로 복제(data-out)하려면 RDS가 붙을 때까지 binlog가 남아 있어야 한다. 길수록 저장 용량이 늘어난다
      binlog_expire_logs_seconds = tostring(var.mysql.binlog_expire_logs_seconds)
    }
  }

  # AWS Lambda가 Azure에 쓸 때 쓰는 신분(main-identity-aws.tf). AWS 값이 정해지기 전에는 enabled = false
  aws_identity = {
    enabled = var.aws_identity.enabled

    issuer   = var.aws_identity.issuer_url
    audience = "api://AzureADTokenExchange"

    # 대상마다 관리 ID를 따로 둔다. 비밀 동기화 Lambda는 Blob을, 파일 동기화 Lambda는 Key Vault를 건드리지 못한다
    #   role_arns: 키 = 용도 이름(페더레이션 자격 증명 이름에 쓴다), 값 = Lambda 실행 역할 ARN(토큰의 sub)
    target = {
      # 흐름 6 Secrets Manager → Key Vault (비밀 쓰기). 범위는 볼트 전체(Key Vault RBAC은 이름 접두사로 좁힐 수 없다)
      key_vault = {
        name      = "${local.namespace}-id-aws-secrets"
        role      = "Key Vault Secrets Officer"
        role_arns = var.aws_identity.role_arns.key_vault
      }
      # 흐름 8 S3 → Blob (Blob 쓰기). 범위는 동기화 컨테이너 하나(func-deploy · 데드레터 컨테이너는 못 쓴다)
      storage = {
        name      = "${local.namespace}-id-aws-blob"
        role      = "Storage Blob Data Contributor"
        role_arns = var.aws_identity.role_arns.storage
      }
    }
  }

  # 켜져 있고 역할 ARN이 하나라도 있는 대상만 만든다
  aws_identity_target = {
    for k, v in local.aws_identity.target : k => v
    if local.aws_identity.enabled && length(v.role_arns) > 0
  }

  # 키 = "{대상}/{용도 이름}"
  aws_identity_credential = merge([
    for k, v in local.aws_identity_target : {
      for name, arn in v.role_arns : "${k}/${name}" => {
        target = k
        name   = name
        arn    = arn
      }
    }
  ]...)

  # MySQL 복제 경보(main-alert.tf). 지표 이름은 Microsoft.DBforMySQL/flexibleServers 의 REST API 이름이다
  mysql_alert = {
    enabled = var.mysql_alert.enabled
    emails  = var.alert_emails

    action_group = {
      name       = "${local.namespace}-ag-mysql"
      short_name = "mysql-repl" # 12자 이하
    }

    metric_namespace = "Microsoft.DBforMySQL/flexibleServers"
    frequency        = "PT1M" # 지표 수집 주기(PT1M)와 같게 평가한다
    window_size      = "PT5M"

    rule = {
      # 복제 지연(초). 5분 평균이 임계값을 넘으면 알린다
      lag = {
        metric_name = "replication_lag"
        aggregation = "Average"
        operator    = "GreaterThan"
        threshold   = var.mysql_alert.lag_threshold_seconds
        severity    = 2
        description = "MySQL 복제 지연이 임계값을 넘었다(RPO 위험)"
      }
      # IO 스레드: 1 = 실행 중, 0 = 멈춤(원본 접속 실패 · VPN 끊김 · 인증 오류)
      io = {
        metric_name = "Replica_IO_Running"
        aggregation = "Maximum"
        operator    = "LessThan"
        threshold   = 1
        severity    = 1
        description = "MySQL 복제 IO 스레드가 멈췄다(RDS에서 binlog를 받지 못함)"
      }
      # SQL 스레드: 1 = 실행 중, 0 = 멈춤(적용 오류. SHOW REPLICA STATUS 의 Last_SQL_Error 확인)
      sql = {
        metric_name = "Replica_SQL_Running"
        aggregation = "Maximum"
        operator    = "LessThan"
        threshold   = 1
        severity    = 1
        description = "MySQL 복제 SQL 스레드가 멈췄다(받은 변경을 적용하지 못함)"
      }
    }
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

    # AWS S3와 서로 동기화하는 컨테이너(containers 중 하나). Lambda 쓰기 권한 · 함수의 이벤트 필터가 이 값을 쓴다
    sync_container = "assets"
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
