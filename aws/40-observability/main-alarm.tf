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
