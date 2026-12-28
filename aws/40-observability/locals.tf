locals {
  org     = "OverTheUniverse"
  project = "TicketService"
  owner   = "HwangGyeongYoon"
  region  = "ap-northeast-2"

  namespace = lower("${local.org}-${local.project}") # overtheuniverse-ticketservice

  # 감시 대상. 20-data의 이름 규칙({namespace}-db-main, {namespace}-redis-app)을 따른다
  db_identifier = "${local.namespace}-db-main"
  redis_cluster_ids = [
    "${local.namespace}-redis-app-001", # 복제 그룹의 노드 1
    "${local.namespace}-redis-app-002", # 복제 그룹의 노드 2
  ]

  sns = {
    name = "ticket-alarm-ops"
  }

  ses = {
    email = "ekviaocnwi420@gmail.com" # 보내는 사람 주소로 인증할 이메일. apply 후 인증 메일의 링크를 눌러야 한다
  }

  # 경보 기준. 부하 테스트(2026-12-18)의 합격 기준과 db.t4g.small 값을 따른다
  alarm = {
    period              = 60        # 1분
    evaluation_periods  = 5         # 5분 연속
    rds_cpu_percent     = 70        # 합격 기준: DB CPU 평균 70% 이하
    rds_connections     = 110       # db.t4g.small 최대 137개의 80%
    rds_free_memory     = 104857600 # 100MB. micro는 부하 중 약 95MB까지 떨어졌다
    redis_cpu_percent   = 70
    datapoints_to_alarm = 5 # 5번 중 5번 넘으면 울린다
  }

  # ALB 정상 대상 수. ALB · 대상 그룹은 AWS Load Balancer Controller가 Ingress를 보고 만든다.
  # 컨트롤러가 붙이는 태그로 찾는다 (50-edge alb_tags와 같은 방식)
  alb_tags = {
    "ingress.k8s.aws/stack" = "ticketing/ticketing"
  }
  target_groups = {
    backend  = "ticketing/ticketing-backend:8080"
    frontend = "ticketing/ticketing-frontend:80"
  }
  alb_min_healthy_hosts = 1 # 정상 대상이 1개 미만이면 울린다

  # 조회할 로그 그룹. 30-compute(Container Insights, EKS 감사 로그)가 만든다
  log_group = {
    application = "/aws/containerinsights/${local.namespace}-eks-main/application"
    performance = "/aws/containerinsights/${local.namespace}-eks-main/performance"
    dataplane   = "/aws/containerinsights/${local.namespace}-eks-main/dataplane"
    audit       = "/aws/eks/${local.namespace}-eks-main/cluster"
  }

  # 저장 쿼리 (main-query.tf). 키는 DR 훈련 단계 번호
  # 쿼리 본문이 정해지면 query 에 넣고 enabled = true
  query = {
    "3-1" = { enabled = false, name = "백엔드 애플리케이션 로그", log_group = "application", query = null }     # 문서 1행
    "3-2" = { enabled = false, name = "백엔드 애플리케이션 로그", log_group = "application", query = null }     # 문서 1행
    "3-3" = { enabled = false, name = "프런트엔드 Nginx 접근 로그", log_group = "application", query = null } # 문서 2행
    "3-4" = { enabled = false, name = "프런트엔드 Nginx 접근 로그", log_group = "application", query = null } # 문서 2행
    "4-2" = { enabled = false, name = "백엔드 로그 중 DB 연결 오류", log_group = "application", query = null } # 문서 3행
    "5-1" = { enabled = false, name = "백엔드 로그 중 Redis 오류", log_group = "application", query = null } # 문서 4행
    "3-5" = { enabled = false, name = "EKS Pod 상태 로그", log_group = "performance", query = null }     # 문서 5행
    "3-6" = { enabled = false, name = "kubelet 검사 실패 로그", log_group = "dataplane", query = null }    # 문서 6행
    "3-7" = { enabled = false, name = "EKS 감사 로그", log_group = "audit", query = null }               # 문서 7행
  }

  # 지표 필터 (main-metricfilter.tf). 패턴이 정해지면 pattern 에 넣고 enabled = true
  metricfilter = {
    enabled   = false
    pattern   = null # {check} 자리에 healthz · readyz 가 들어간다
    checks    = ["healthz", "readyz"]
    namespace = "TicketService/DR/EksToAks" # main-alarm.tf eks_to_aks_failures 가 읽는 값과 같아야 한다
  }
}