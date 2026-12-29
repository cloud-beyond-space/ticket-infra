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
    name = "ticket-alarm-ops" # 15-vpn sns_alert_arn 이 이 이름으로 ARN을 만든다
  }

  # RDS 이벤트 구독 (main-rds-event.tf). 문서 9행: DB 인스턴스 종료 · 재시작 · 장애 조치
  rds_event = {
    categories = ["availability", "failover"] # availability: 종료 · 재시작, failover: 장애 조치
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

  # 저장 쿼리 (main-query.tf). 키는 DR 훈련 단계 번호. 본문은 DR-171 07 문서를 따른다
  query = {
    "3-1" = {
      enabled   = true
      name      = "백엔드 WARN·ERROR 로그"
      log_group = "application"
      query     = <<-EOT
        fields @timestamp, kubernetes.pod_name, log_processed.log.level, log_processed.log.logger, log_processed.message
        | filter kubernetes.namespace_name = "ticketing" and kubernetes.container_name = "backend"
        | filter log_processed.log.level in ["ERROR", "WARN"]
        | sort @timestamp desc
        | limit 200
      EOT
    }
    "3-2" = {
      enabled   = true
      name      = "백엔드 WARN·ERROR 분당 건수"
      log_group = "application"
      query     = <<-EOT
        filter kubernetes.namespace_name = "ticketing" and kubernetes.container_name = "backend"
        | filter log_processed.log.level in ["ERROR", "WARN"]
        | stats count(*) as cnt by bin(1m) as minute, log_processed.log.level, log_processed.log.logger
        | sort minute desc
      EOT
    }
    "3-3" = {
      enabled   = true
      name      = "프론트 nginx 상태 코드 분당 건수"
      log_group = "application"
      query     = <<-EOT
        filter kubernetes.namespace_name = "ticketing" and kubernetes.container_name = "frontend"
        | filter ispresent(log_processed.status)
        | stats count(*) as cnt by bin(1m) as minute, log_processed.status
        | sort minute desc
      EOT
    }
    "3-4" = {
      enabled   = true
      name      = "프론트 nginx 5xx 요청 목록"
      log_group = "application"
      query     = <<-EOT
        fields @timestamp, kubernetes.pod_name, log_processed.method, log_processed.uri, log_processed.status, log_processed.duration, log_processed.request_id
        | filter kubernetes.namespace_name = "ticketing" and kubernetes.container_name = "frontend"
        | filter log_processed.status >= 500
        | sort @timestamp desc
        | limit 200
      EOT
    }
    "3-5" = {
      enabled   = true
      name      = "파드 재시작·준비 상태 (분 단위)"
      log_group = "performance"
      query     = <<-EOT
        filter Type = "Pod" and Namespace = "ticketing"
        | stats max(pod_number_of_container_restarts) as restarts, min(pod_status_ready) as ready, max(pod_status_running) as running by bin(1m) as minute, kubernetes.pod_name
        | sort minute desc
      EOT
    }
    "3-6" = {
      enabled   = true
      name      = "프로브 실패 (kubelet)"
      log_group = "dataplane"
      query     = <<-EOT
        fields @timestamp, hostname, message
        | filter systemd_unit = "kubelet.service" and message like /Probe failed/ and message like /ticketing\//
        | sort @timestamp desc
        | limit 200
      EOT
    }
    "3-7" = {
      enabled   = true
      name      = "ticketing 변경 이력 (누가 scale·delete 했나)"
      log_group = "audit"
      query     = <<-EOT
        fields @timestamp, user.username, verb, objectRef.resource, objectRef.subresource, objectRef.name, responseStatus.code
        | filter @logStream like /kube-apiserver-audit/
        | filter objectRef.namespace = "ticketing" and verb in ["create", "update", "patch", "delete"]
        | filter objectRef.resource in ["deployments", "replicasets", "pods", "services", "ingresses", "horizontalpodautoscalers", "configmaps", "jobs"]
        | filter user.username not like /^system:/
        | sort @timestamp desc
        | limit 200
      EOT
    }
    "4-2" = {
      enabled   = true
      name      = "백엔드 DB 연결 오류"
      log_group = "application"
      query     = <<-EOT
        fields @timestamp, kubernetes.pod_name, log_processed.log.level, log_processed.log.logger, log_processed.message
        | filter kubernetes.namespace_name = "ticketing" and kubernetes.container_name = "backend"
        | filter @message like /(?i)(HikariPool|JdbcConnection|Communications link failure|SQLTransient|Connection refused|timed out|read-only|SQLException)/
        | sort @timestamp desc
        | limit 200
      EOT
    }
    "5-1" = {
      enabled   = true
      name      = "백엔드 Redis 오류"
      log_group = "application"
      query     = <<-EOT
        fields @timestamp, kubernetes.pod_name, log_processed.log.level, log_processed.log.logger, log_processed.message
        | filter kubernetes.namespace_name = "ticketing" and kubernetes.container_name = "backend"
        | filter log_processed.log.level in ["ERROR", "WARN"] and @message like /(?i)(redis|lettuce)/
        | sort @timestamp desc
        | limit 200
      EOT
    }
  }

  # 지표 필터 (main-metricfilter.tf). {check} 자리에 healthz · readyz 가 들어간다
  metricfilter = {
    enabled   = true
    pattern   = "{ $.kubernetes.namespace_name = \"monitoring\" && $.kubernetes.pod_name = \"ticket-warm-monitor-*\" && $.kubernetes.container_name = \"blackbox\" && $.log = \"*Probe failed*module={check} *\" }"
    checks    = ["healthz", "readyz"]
    namespace = "TicketService/DR/EksToAks" # main-alarm.tf eks_to_aks_failures 가 읽는 값과 같아야 한다
  }

  # SES 평판 경보 (main-ses.tf). 기준은 DR-171 05 문서
  ses_alarm = {
    bounce = {
      description = "SES 반송률 5% 이상"
      metric_name = "Reputation.BounceRate"
      threshold   = 0.05
    }
    complaint = {
      description = "SES 스팸 신고율 0.1% 이상"
      metric_name = "Reputation.ComplaintRate"
      threshold   = 0.001
    }
  }
}