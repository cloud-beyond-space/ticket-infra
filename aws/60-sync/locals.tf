locals {
  org     = "OverTheUniverse"
  project = "TicketService"
  owner   = "HwangGyeongYoon"
  region  = "ap-northeast-2"

  namespace = lower("${local.org}-${local.project}") # overtheuniverse-ticketservice

  account_id           = data.aws_caller_identity.current.account_id
  permissions_boundary = "arn:aws:iam::${local.account_id}:policy/team-terraform-apply"

  # 아래 계층에서 온 값
  vpc_id = data.terraform_remote_state.network.outputs.vpc["main"].id
  app_subnet_ids = [
    data.terraform_remote_state.network.outputs.subnet["app-a"].id,
    data.terraform_remote_state.network.outputs.subnet["app-b"].id,
  ]
  files_bucket = data.terraform_remote_state.data_layer.outputs.s3["files"]

  # 양쪽이 같이 쓰는 비밀 값만 맞춘다. 이 접두사로 시작하는 것만 대상이다.
  # RDS 비밀번호처럼 환경마다 달라야 하는 값(ticketing/eks/...)은 넘기지 않는다
  shared_secret_prefix = "ticketing/shared/"

  # Azure에 로그인할 서비스 주체 정보를 담는 비밀 값. 그릇만 만들고 값은 사람이 넣는다.
  # 형식: {"tenant_id": "...", "client_id": "...", "client_secret": "..."}
  azure_credential_secret = {
    name                    = "ticketing/sync/azure"
    recovery_window_in_days = 0
  }

  lambda = {
    runtime     = "python3.13"
    timeout     = 60
    memory_size = 512 # 파일은 메모리에 올려서 옮긴다. 큰 파일을 다루려면 늘린다

    secret = {
      name    = "secret-sync"
      handler = "secret_sync.handler"
    }
    file = {
      name    = "file-sync"
      handler = "file_sync.handler"
    }
  }

  # 하루 한 번 양쪽을 비교해 빠진 것을 맞춘다 (UTC 18:00 = 한국 03:00)
  reconcile_schedule = "cron(0 18 * * ? *)"

  log_retention_in_days = 7

  # Azure Private Endpoint 주소를 VPC 안에서 사설 IP로 풀기 위한 사설 호스팅 영역
  private_zone = {
    key_vault = "privatelink.vaultcore.azure.net"
    blob      = "privatelink.blob.core.windows.net"
  }
}
