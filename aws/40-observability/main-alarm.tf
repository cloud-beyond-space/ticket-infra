#
# RDS
#
resource "aws_cloudwatch_metric_alarm" "rds_cpu" {
  alarm_name        = "${local.namespace}-alarm-rds-cpu"
  alarm_description = "RDS CPU ${local.alarm.rds_cpu_percent}% 초과"

  namespace   = "AWS/RDS"
  metric_name = "CPUUtilization"
  dimensions = {
    DBInstanceIdentifier = local.db_identifier
  }

  statistic           = "Average"
  period              = local.alarm.period
  evaluation_periods  = local.alarm.evaluation_periods
  datapoints_to_alarm = local.alarm.datapoints_to_alarm
  comparison_operator = "GreaterThanThreshold"
  threshold           = local.alarm.rds_cpu_percent

  alarm_actions = [data.aws_sns_topic.alert.arn]
  ok_actions    = [data.aws_sns_topic.alert.arn]

  tags = {
    Name = "${local.namespace}-alarm-rds-cpu"
  }
}

resource "aws_cloudwatch_metric_alarm" "rds_connections" {
  alarm_name        = "${local.namespace}-alarm-rds-connections"
  alarm_description = "RDS 연결 수 ${local.alarm.rds_connections}개 초과"

  namespace   = "AWS/RDS"
  metric_name = "DatabaseConnections"
  dimensions = {
    DBInstanceIdentifier = local.db_identifier
  }

  statistic           = "Maximum"
  period              = local.alarm.period
  evaluation_periods  = local.alarm.evaluation_periods
  datapoints_to_alarm = local.alarm.datapoints_to_alarm
  comparison_operator = "GreaterThanThreshold"
  threshold           = local.alarm.rds_connections

  alarm_actions = [data.aws_sns_topic.alert.arn]
  ok_actions    = [data.aws_sns_topic.alert.arn]

  tags = {
    Name = "${local.namespace}-alarm-rds-connections"
  }
}

resource "aws_cloudwatch_metric_alarm" "rds_memory" {
  alarm_name        = "${local.namespace}-alarm-rds-memory"
  alarm_description = "RDS 남은 메모리 100MB 미만"

  namespace   = "AWS/RDS"
  metric_name = "FreeableMemory"
  dimensions = {
    DBInstanceIdentifier = local.db_identifier
  }

  statistic           = "Minimum"
  period              = local.alarm.period
  evaluation_periods  = local.alarm.evaluation_periods
  datapoints_to_alarm = local.alarm.datapoints_to_alarm
  comparison_operator = "LessThanThreshold"
  threshold           = local.alarm.rds_free_memory

  alarm_actions = [data.aws_sns_topic.alert.arn]
  ok_actions    = [data.aws_sns_topic.alert.arn]

  tags = {
    Name = "${local.namespace}-alarm-rds-memory"
  }
}

#
# ElastiCache Redis (노드마다 하나씩. 장애 조치로 primary가 바뀌어도 감시가 이어진다)
#
resource "aws_cloudwatch_metric_alarm" "redis_cpu_0" {
  alarm_name        = "${local.namespace}-alarm-redis-cpu-0"
  alarm_description = "Redis 엔진 CPU ${local.alarm.redis_cpu_percent}% 초과 (${local.redis_cluster_ids[0]})"

  namespace   = "AWS/ElastiCache"
  metric_name = "EngineCPUUtilization"
  dimensions = {
    CacheClusterId = local.redis_cluster_ids[0]
  }

  statistic           = "Average"
  period              = local.alarm.period
  evaluation_periods  = local.alarm.evaluation_periods
  datapoints_to_alarm = local.alarm.datapoints_to_alarm
  comparison_operator = "GreaterThanThreshold"
  threshold           = local.alarm.redis_cpu_percent

  alarm_actions = [data.aws_sns_topic.alert.arn]
  ok_actions    = [data.aws_sns_topic.alert.arn]

  tags = {
    Name = "${local.namespace}-alarm-redis-cpu-0"
  }
}

resource "aws_cloudwatch_metric_alarm" "redis_cpu_1" {
  alarm_name        = "${local.namespace}-alarm-redis-cpu-1"
  alarm_description = "Redis 엔진 CPU ${local.alarm.redis_cpu_percent}% 초과 (${local.redis_cluster_ids[1]})"

  namespace   = "AWS/ElastiCache"
  metric_name = "EngineCPUUtilization"
  dimensions = {
    CacheClusterId = local.redis_cluster_ids[1]
  }

  statistic           = "Average"
  period              = local.alarm.period
  evaluation_periods  = local.alarm.evaluation_periods
  datapoints_to_alarm = local.alarm.datapoints_to_alarm
  comparison_operator = "GreaterThanThreshold"
  threshold           = local.alarm.redis_cpu_percent

  alarm_actions = [data.aws_sns_topic.alert.arn]
  ok_actions    = [data.aws_sns_topic.alert.arn]

  tags = {
    Name = "${local.namespace}-alarm-redis-cpu-1"
  }
}

#
# ALB 정상 대상 수 (구성도 2번 권장. 대상 그룹마다 하나씩)
#
data "aws_lb" "ingress" {
  tags = local.alb_tags
}

data "aws_lb_target_group" "app" {
  for_each = local.target_groups

  tags = merge(local.alb_tags, {
    "ingress.k8s.aws/resource" = each.value
  })
}

resource "aws_cloudwatch_metric_alarm" "alb_healthy_hosts" {
  for_each = local.target_groups

  alarm_name        = "${local.namespace}-alarm-alb-healthy-${each.key}"
  alarm_description = "ALB ${each.key} 정상 대상 ${local.alb_min_healthy_hosts}개 미만"

  namespace   = "AWS/ApplicationELB"
  metric_name = "HealthyHostCount"
  dimensions = {
    LoadBalancer = data.aws_lb.ingress.arn_suffix
    TargetGroup  = data.aws_lb_target_group.app[each.key].arn_suffix
  }

  statistic           = "Minimum"
  period              = local.alarm.period
  evaluation_periods  = local.alarm.evaluation_periods
  datapoints_to_alarm = local.alarm.datapoints_to_alarm
  comparison_operator = "LessThanThreshold"
  threshold           = local.alb_min_healthy_hosts

  alarm_actions = [data.aws_sns_topic.alert.arn]
  ok_actions    = [data.aws_sns_topic.alert.arn]

  tags = {
    Name = "${local.namespace}-alarm-alb-healthy-${each.key}"
  }
}

# ---------------------------------------------------------------------------
# 교차 감시(EKS → AKS) 실패 경보
# EKS 감시 Pod가 30초마다 Azure 입구의 /healthz · /readyz 를 검사하고, 실패 횟수는 main-metricfilter.tf 가 센다.
# 기존 경보(ticket-dr-eks-to-aks-healthz · readyz)는 지표가 끊겼을 때만 울린다.
# 값이 올라오는데 실패인 경우(대기 쪽 backend 가 죽었을 때)를 이 경보가 잡는다.
# 1회차 훈련(2026-12-26)에서 Azure backend 가 0이던 25분 동안 아무 경보도 울리지 않았다.
# ---------------------------------------------------------------------------
resource "aws_cloudwatch_metric_alarm" "eks_to_aks_failures" {
  for_each = toset(["healthz", "readyz"])

  alarm_name        = "ticket-dr-eks-to-aks-${each.key}-failures"
  alarm_description = "EKS → AKS 교차 감시: Azure 대기 쪽 /${each.key} 실패가 3분 연속"

  namespace   = "TicketService/DR/EksToAks"
  metric_name = "${each.key}Failures"

  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 3
  datapoints_to_alarm = 3
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 1
  treat_missing_data  = "notBreaching" # 지표가 끊긴 경우는 기존 경보가 맡는다

  alarm_actions = [data.aws_sns_topic.alert.arn]
  ok_actions    = [data.aws_sns_topic.alert.arn]

  tags = {
    Name = "ticket-dr-eks-to-aks-${each.key}-failures"
  }
}
