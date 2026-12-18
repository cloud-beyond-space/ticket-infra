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

  # Blob 이벤트(업로드 · 삭제)를 Event Grid로 내보낸다. 구독(→ 함수)은 함수 코드 배포 후 추가한다
  eventgrid = {
    name       = "storage"
    topic_type = "Microsoft.Storage.StorageAccounts"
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
