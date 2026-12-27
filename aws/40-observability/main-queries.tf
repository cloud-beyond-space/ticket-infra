# Logs Insights 저장 쿼리 (DR-Test/*). 콘솔로 만들던 것을 코드로 옮겼다(2026-12-27)
# 쿼리 본문은 queries/dr-test.json 에 있다
resource "aws_cloudwatch_query_definition" "dr_test" {
  for_each = { for q in jsondecode(file("${path.module}/queries/dr-test.json")) : q.name => q }

  name            = each.value.name
  log_group_names = each.value.log_groups
  query_string    = each.value.query
}
