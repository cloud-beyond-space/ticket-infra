output "sns" {
  value = {
    (local.sns.name) = {
      arn = data.aws_sns_topic.alert.arn
    }
  }
}

output "alarm" {
  value = {
    rds-cpu         = aws_cloudwatch_metric_alarm.rds_cpu.alarm_name
    rds-connections = aws_cloudwatch_metric_alarm.rds_connections.alarm_name
    rds-memory      = aws_cloudwatch_metric_alarm.rds_memory.alarm_name
    redis-cpu-0     = aws_cloudwatch_metric_alarm.redis_cpu_0.alarm_name
    redis-cpu-1     = aws_cloudwatch_metric_alarm.redis_cpu_1.alarm_name
  }
}

output "ses" {
  value = {
    email = aws_sesv2_email_identity.this.email_identity
  }
}
