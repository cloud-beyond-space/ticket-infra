locals {
  org     = "OverTheUniverse"
  project = "TicketService"
  owner   = "HwangGyeongYoon"
  region  = "ap-northeast-2"

  namespace = lower("${local.org}-${local.project}") # overtheuniverse-ticketservice

  default_tags = {
    Organization = local.org
    Project      = local.project
    Owner        = local.owner
    ManagedBy    = "Terraform"
  }

  # 이름 두 개를 쓴다
  #   service: 사용자가 접속하는 주소. 평상시 CloudFront, 장애 시 Azure Application Gateway
  #   origin : CloudFront가 뒤에서 부르는 ALB 주소 (구성도: Route 53 aws-origin zone). 상태 확인도 이 주소를 본다
  fqdn = {
    service = "ticket.${var.domain}"
    origin  = "aws-origin.${var.domain}"
  }

  # ALB는 Terraform이 아니라 AWS Load Balancer Controller가 Ingress를 보고 만든다.
  # 컨트롤러가 붙이는 태그(네임스페이스/Ingress 이름)로 찾는다
  alb_tags = {
    "ingress.k8s.aws/stack" = "ticketing/ticketing"
  }

  cloudfront = {
    name        = "main"
    price_class = "PriceClass_200" # 한국·일본 엣지 포함

    # 예매 API와 화면은 사용자마다 달라 캐시하지 않고 그대로 넘긴다 (AWS 관리형 정책 이름)
    cache_policy          = "Managed-CachingDisabled"
    origin_request_policy = "Managed-AllViewer"
  }

  waf = {
    name       = "main"
    rate_limit = 2000 # 같은 IP에서 5분 동안 허용하는 요청 수
  }

  # 리전 장애 감지. 상태 확인은 서울 밖 여러 지점에서 ALB를 직접 본다.
  # 사용자 주소(service)를 보면 전환 뒤에는 Azure를 보게 되어 판단이 뒤바뀐다
  health_check = {
    name              = "aws-origin"
    path              = "/healthz" # frontend의 상태 확인 경로
    request_interval  = 30         # 초. 10으로 줄이면 감지가 빨라지고 요금이 붙는다
    failure_threshold = 3          # 연속 3번 실패 = 약 90초
  }

  failover = {
    ttl = 60 # 전환 뒤 사용자에게 퍼지는 데 걸리는 최대 시간(초)
  }

  # DR 복제 감시 경보 (main-dr-alarm.tf). 기준은 DR-171 문서. 키가 경보 이름의 끝부분이 된다
  dr_alarm = {
    namespace = "DR/Test" # dr-monitor의 METRIC_NAMESPACE 와 같아야 한다
    period    = 60

    metric = {
      replica-stopped = {
        description        = "Azure MySQL 복제가 멈춤 (IO 또는 SQL 스레드 정지)"
        metric_name        = "ReplicaRunning"
        statistic          = "Minimum"
        threshold          = 1
        evaluation_periods = 2
        treat_missing_data = "notBreaching"
      }
      monitor-missing = {
        description        = "dr-monitor 지표가 올라오지 않음. 복제 상태를 알 수 없음"
        metric_name        = "MonitorHeartbeat"
        statistic          = "Maximum"
        threshold          = 1
        evaluation_periods = 3
        treat_missing_data = "breaching" # 지표가 없는 것 자체가 감시 멈춤이다
      }
    }

    expression = {
      replica-lag = {
        description        = "복제 지연이 30초를 넘음"
        metric_name        = "ReplicationLagSeconds"
        threshold          = 30 # MAX_REPL_LAG 와 같은 값
        evaluation_periods = 3
      }
      heartbeat-age = {
        description        = "Azure에 복제된 마지막 heartbeat가 60초보다 오래됨"
        metric_name        = "HeartbeatAgeSeconds"
        threshold          = 60 # MAX_HEARTBEAT_AGE 와 같은 값
        evaluation_periods = 3
      }
    }
  }
}