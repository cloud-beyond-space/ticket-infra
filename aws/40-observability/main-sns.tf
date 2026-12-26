# 경보 알림 주제 (ticket-alarm-ops). 모니터링 담당이 AWS에서 만들고 구독을 관리한다. 여기서는 이름으로 읽기만 한다
data "aws_sns_topic" "alert" {
  name = local.sns.name
}