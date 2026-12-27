# CloudWatch 대시보드. 콘솔로 만들던 것을 코드로 옮겼다(2026-12-27)
# 상태 확인 ID 와 ALB 이름이 들어가므로 50-edge 와 앱 배포가 끝난 뒤, 맨 마지막에 apply 한다
# 화면을 콘솔에서 고쳤으면 "작업 → 소스 보기"의 JSON 을 dashboards/*.json.tftpl 에 옮기고 ID 자리를 ${...} 로 바꾼다
resource "aws_cloudwatch_dashboard" "this" {
  for_each = local.dashboards

  dashboard_name = each.key
  dashboard_body = templatefile("${path.module}/dashboards/${each.value}.json.tftpl", local.dashboard_vars)
}
