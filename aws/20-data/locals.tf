locals {
  org     = "OverTheUniverse"
  project = "TicketService"
  owner   = "HwangGyeongYoon"
  region  = "ap-northeast-2"

  namespace = lower("${local.org}-${local.project}") # overtheuniverse-ticketservice

  # 10-network에서 온 값
  vpc_id = data.terraform_remote_state.network.outputs.vpc["main"].id

  # EKS 파드가 있는 앱 서브넷 대역. DB·Redis는 여기서 오는 접속만 받는다
  app_cidr_blocks = [
    data.terraform_remote_state.network.outputs.subnet["app-a"].cidr_block,
    data.terraform_remote_state.network.outputs.subnet["app-b"].cidr_block,
  ]

  # 앱 기준: Ticket-main/infra/eks/rds.sh (MySQL 8.4, db.t4g.small, gp3 20GB, 암호화, TLS 필수)
  db = {
    name = "main"

    engine            = "mysql"
    engine_version    = "8.4"
    instance_class    = "db.t4g.small"
    allocated_storage = 20
    storage_type      = "gp3"
    storage_encrypted = true
    multi_az          = true # 구성도: RDS 주 DB(A) · 대기(B)

    db_name  = "ticketing"
    username = "admin"

    backup_retention_period = 7 # 자동 백업 7일 (AWS Backup 연속 백업과 같은 값). 0이면 binlog가 꺼진다
    skip_final_snapshot     = true
    deletion_protection     = false

    subnet_ids = [
      data.terraform_remote_state.network.outputs.subnet["db-a"].id,
      data.terraform_remote_state.network.outputs.subnet["db-b"].id,
    ]

    parameter_group = {
      family                   = "mysql8.4"
      require_secure_transport = "1"  # 앱 overlay eks-rds의 DB_SSL_MODE=REQUIRED와 맞춘다
      gtid_mode                = "ON" # DR 팀 요청(DR-76): RDS ↔ Azure GTID 복제
      enforce_gtid_consistency = "ON" # gtid-mode ON의 필수 조건
    }

    allow_access = {
      port = 3306
    }
  }

  redis = {
    name = "app"

    engine               = "redis"
    engine_version       = "7.1"
    node_type            = "cache.t4g.micro"
    num_cache_clusters   = 2 # 구성도: Redis 기본(A) · 복제본(B)
    parameter_group_name = "default.redis7"

    automatic_failover_enabled = true
    multi_az_enabled           = true
    at_rest_encryption_enabled = true
    transit_encryption_enabled = true # 비밀번호(AUTH)를 쓰려면 TLS가 필요하다. 앱은 REDIS_SSL=true

    subnet_ids = [
      data.terraform_remote_state.network.outputs.subnet["cache-a"].id,
      data.terraform_remote_state.network.outputs.subnet["cache-b"].id,
    ]

    allow_access = {
      port = 6379
    }
  }

  # 이름은 앱 매니페스트(k8s/overlays/eks-sm/secretproviderclass.yaml)가 읽는 값과 같아야 한다
  secret = {
    name = "ticketing/eks/backend"

    recovery_window_in_days = 0 # 실습 환경: destroy 후 같은 이름으로 바로 다시 만들 수 있게
  }

  s3 = {
    files = {
      name            = "files"
      force_destroy   = true # 실습 환경: destroy 때 객체가 남아 있어도 지운다
      noncurrent_days = 7    # 이전 버전은 7일 뒤 삭제
    }
  }

  replication = {
    username    = "repl_azure"
    secret_name = "ticketing/dr/replication"
  }
  # AWS Backup. 복구 지점은 기본 볼트(Default)에 둔다
  backup = {
    vault_name = "Default" # Terraform이 만들거나 지우지 않는다

    role_arn = data.terraform_remote_state.iam.outputs.iamrole["backup"].arn

    start_window      = 60  # 분
    completion_window = 180 # 분

    # RDS: 자동 백업(연속) 7일 + 주기 백업(매주 스냅샷) 5년
    rds = {
      name                    = "rds"
      continuous_schedule     = "cron(0 17 * * ? *)"   # 매일 17:00 UTC = 02:00 KST
      continuous_delete_after = 7                      # 일
      weekly_schedule         = "cron(0 18 ? * SAT *)" # 토 18:00 UTC = 일 03:00 KST
      weekly_delete_after     = 1825                   # 일 (365 x 5)
    }

    # S3 파일 버킷: 자동 백업(연속) 7일. 주기 백업 없음
    s3 = {
      name                    = "s3"
      continuous_schedule     = "cron(0 17 * * ? *)" # 매일 17:00 UTC = 02:00 KST
      continuous_delete_after = 7                    # 일
    }
  }
}
