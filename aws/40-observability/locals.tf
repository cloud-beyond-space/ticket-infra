locals {
  org     = "OverTheUniverse"
  project = "TicketService"
  owner   = "HwangGyeongYoon"
  region  = "ap-northeast-2"

  namespace = lower("${local.org}-${local.project}") # overtheuniverse-ticketservice

  account_id = data.aws_caller_identity.current.account_id

  # 감시 대상. 20-data의 이름 규칙({namespace}-db-main, {namespace}-redis-app)을 따른다
  db_identifier = "${local.namespace}-db-main"
  redis_cluster_ids = [
    "${local.namespace}-redis-app-001", # 복제 그룹의 노드 1
    "${local.namespace}-redis-app-002", # 복제 그룹의 노드 2
  ]

  sns = {
    name  = "alert"
    email = "ekviaocnwi420@gmail.com" # 알림 받을 이메일. apply 후 받은 편지함에서 구독 확인(Confirm subscription)을 눌러야 메일이 온다
  }

  ses = {
    email = "ekviaocnwi420@gmail.com" # 보내는 사람 주소로 인증할 이메일. apply 후 인증 메일의 링크를 눌러야 한다
  }

  # 경보 기준. 부하 테스트(2026-12-18)의 합격 기준과 db.t4g.small 값을 따른다
  alarm = {
    period             = 60        # 1분
    evaluation_periods = 5         # 5분 연속
    rds_cpu_percent    = 70        # 합격 기준: DB CPU 평균 70% 이하
    rds_connections    = 110       # db.t4g.small 최대 137개의 80%
    rds_free_memory    = 104857600 # 100MB. micro는 부하 중 약 95MB까지 떨어졌다
    redis_cpu_percent  = 70
  }

  # RDS 이벤트(장애 조치, 장애, 재부팅 등) → 알림
  rds_event_pattern = jsonencode({
    source        = ["aws.rds"]
    "detail-type" = ["RDS DB Instance Event"]
    resources     = ["arn:aws:rds:${local.region}:${local.account_id}:db:${local.db_identifier}"]
  })
}
