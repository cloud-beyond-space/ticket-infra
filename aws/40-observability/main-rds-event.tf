#
# RDS 이벤트 구독 (여민님 문서 9행)
# DB 인스턴스 종료 · 재시작 · 장애 조치가 생기면 RDS가 SNS(ticket-alarm-ops)로 바로 보낸다. CloudWatch를 거치지 않는다
# 기록 조회는 RDS 콘솔 이벤트 탭, aws rds describe-events(14일)로 한다
#
resource "aws_db_event_subscription" "db_main" {
  name      = "${local.namespace}-event-db-main"
  sns_topic = aws_sns_topic.alert.arn

  source_type      = "db-instance"
  source_ids       = [local.db_identifier]
  event_categories = local.rds_event.categories

  tags = { Name = "${local.namespace}-event-db-main" }
}
