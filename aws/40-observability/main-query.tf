#
# Logs Insights 저장 쿼리 (여민님 문서 1~7행)
# DR 훈련 단계마다 볼 로그를 콘솔에 미리 저장해 둔다. 로그 수집은 30-compute가 한다
# 이름은 DR 팀이 훈련 단계 번호로 찾도록 "DR-Test/<단계> <로그명>"으로 짓는다
#
resource "aws_cloudwatch_query_definition" "this" {
  for_each = { for k, v in local.query : k => v if v.enabled }

  name            = "DR-Test/${each.key} ${each.value.name}"
  log_group_names = [local.log_group[each.value.log_group]]
  query_string    = each.value.query
}

#
# 문서 9행(RDS 이벤트), 10행(경보 상태 변경)은 저장 쿼리를 만들지 않는다. EventBridge를 쓰지 않기로 했다
# 9행: RDS 콘솔 이벤트 탭, aws rds describe-events (14일). 메일은 main-rds-event.tf
# 10행: CloudWatch 경보 기록 탭, aws cloudwatch describe-alarm-history (30일). 메일은 경보의 alarm_actions · ok_actions
#
