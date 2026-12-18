locals {
  namespace  = var.namespace
  short_name = var.short_name
  tags       = var.tags

  resource_group_name = var.resource_group_name
  location            = var.location

  # Azure Functions Flex Consumption: 이벤트(Blob · Event Grid)를 받아 메일 발송 등 비동기 작업을 한다
  func = {
    name = "${local.short_name}-func"

    # 함수 코드는 아직 없다. backend와 같은 Java 21로 둔다
    runtime_name    = "java"
    runtime_version = "21"

    maximum_instance_count = var.func.maximum_instance_count
    instance_memory_in_mb  = var.func.instance_memory_in_mb

    deploy_container = "func-deploy"

    # 관리 ID로 Storage에 접근한다(공유 키 비활성)
    storage_role = "Storage Blob Data Owner"
  }

  tenant_id = data.azurerm_client_config.current.tenant_id

  # Event Grid 시스템 토픽. 키 = 이벤트 원본(리소스 이름에 쓴다)
  #   storage  : Blob 업로드 · 삭제
  #   keyvault : 비밀 새 버전 생성
  eventgrid = {
    storage = {
      topic_type = "Microsoft.Storage.StorageAccounts"
      source_id  = var.storage.id
    }
    keyvault = {
      topic_type = "Microsoft.KeyVault.vaults"
      source_id  = var.key_vault.id
    }
  }

  # Azure → AWS 동기화(구성도 7 · 9번). 반대 방향(6 · 8번)은 AWS Lambda가 맡는다
  sync = {
    # 함수 ID가 Key Vault 비밀 값을 읽는다(Blob은 func.storage_role로 이미 읽는다)
    key_vault_role = "Key Vault Secrets User"

    # 출처 표시의 키 이름(Key Vault 비밀 태그 · Blob 메타데이터 · AWS 태그 · S3 메타데이터). 값은 aws 또는 azure
    # 함수는 origin=aws 인 것을 되돌려 보내지 않는다(무한 루프 방지). AWS Lambda도 같은 키로 origin=aws 를 붙여야 한다
    # 영문자로 시작하는 영숫자만 된다(Blob 메타데이터 키 규칙. 하이픈을 넣으면 함수가 시작할 때 실패한다)
    origin_tag = "origin"

    # 동기화 범위(함수 앱 설정과 Event Grid 필터가 같은 값을 쓴다)
    key_vault_prefix    = var.sync.key_vault_prefix    # 이 접두사로 시작하는 비밀만 보낸다
    aws_secret_prefix   = var.sync.aws_secret_prefix   # Secrets Manager 이름 앞에만 붙는다
    blob_container      = var.storage.sync_container   # 이 컨테이너의 Blob만 보낸다
    blob_delete_enabled = var.sync.blob_delete_enabled # false면 함수가 삭제 이벤트를 건너뛴다

    # 이벤트 구독. 키 = 구독 이름, function = 함수 코드의 함수 이름(@FunctionName)과 같아야 한다
    subscriptions = {
      keyvault-to-secretsmanager = {
        topic       = "keyvault"
        function    = "KeyVaultToSecretsManager"
        event_types = ["Microsoft.KeyVault.SecretNewVersionCreated"] # 새 비밀 · 새 버전 모두 발생한다

        # Key Vault 이벤트의 subject는 비밀 이름이다. 동기화 접두사로 시작하는 비밀만 받는다(Azure 전용 비밀 제외)
        subjects = [var.sync.key_vault_prefix]
      }
      blob-to-s3 = {
        topic       = "storage"
        function    = "BlobToS3"
        event_types = ["Microsoft.Storage.BlobCreated", "Microsoft.Storage.BlobDeleted"]

        # 동기화 컨테이너만 받는다(data 모듈 storage.sync_container). func-deploy · 데드레터 컨테이너는 제외한다
        # Blob 이벤트 subject 형식: /blobServices/default/containers/{컨테이너}/blobs/{경로}
        subjects = ["/blobServices/default/containers/${var.storage.sync_container}/"]
      }
    }

    delivery_schema = "EventGridSchema"

    # 재시도: 횟수 · 시간 중 먼저 닿는 쪽에서 멈추고 데드레터로 보낸다(기본값 30회 · 1440분과 같다)
    retry = {
      max_delivery_attempts = 30
      event_time_to_live    = 1440 # 분
    }

    # 전달하지 못한 이벤트를 두는 컨테이너. {컨테이너}/{구독 이름 대문자}/YYYY/M/D/H/{id}.json 으로 쌓인다
    dead_letter = {
      container = "eventgrid-deadletter"
      role      = "Storage Blob Data Contributor" # 시스템 토픽 ID에 준다
    }
  }

  # 함수 → AWS 인증(비밀번호 없이). main-aws-federation.tf 참고
  aws_federation = {
    name = "aws-sync"

    # v1 토큰을 쓴다: iss = https://sts.windows.net/{tenant}/, aud = App ID URI
    # (v2면 iss = https://login.microsoftonline.com/{tenant}/v2.0, aud = 앱 client id GUID로 바뀐다)
    access_token_version = 1

    issuer = "https://sts.windows.net/${local.tenant_id}/" # 끝의 / 까지 iss 클레임과 같아야 한다
  }

  # 예매 확인 메일. Azure 관리 도메인(xxxx.azurecomm.net)으로 시작하고, 운영 도메인은 나중에 연결한다
  email = {
    name          = "${local.short_name}-email"
    acs_name      = "${local.short_name}-acs"
    data_location = "Korea"
    domain        = "AzureManagedDomain"
    management    = "AzureManaged"

    # 함수 ID가 ACS로 메일을 보낼 수 있게 한다
    sender_role = "Contributor"
  }
}
