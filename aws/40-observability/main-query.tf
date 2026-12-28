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
# 문서 9행(RDS 이벤트), 10행(경보 상태 변경)은 EventBridge가 있어야 Logs Insights로 조회된다
# EventBridge 사용 여부가 정해지면 추가한다. 그전까지는 RDS 콘솔 이벤트, CloudWatch 경보 기록 탭에서 본다
#
