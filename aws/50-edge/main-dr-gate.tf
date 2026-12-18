#
# DR 전환 통제 (DR 팀 추가). 변수를 넣지 않으면 아무것도 만들지 않고, 기존 장애 조치 동작이 그대로 유지된다
#
# 1. Azure 상태 확인 (dr_azure_health_check)
#    보조 레코드(Azure)에 상태 확인을 붙인다. 상태 확인이 없으면 Route 53은 보조를 늘 정상으로 보고,
#    AWS가 실패한 지 약 90초 만에 준비되지 않은 Azure로 사용자를 보낸다(승격 전 복제본 DB에 쓰일 위험).
#    붙이면 Azure 앱이 정상으로 응답할 때(= DB 승격 뒤 앱을 올린 뒤)에만 넘어간다.
#    주 · 보조가 둘 다 비정상인 동안 Route 53은 주(CloudFront)를 돌려준다 → 사용자는 CloudFront 점검 페이지를 본다
#
# 2. 스위치 (dr_switch)
#    Azure 스토리지 정적 웹사이트의 aws-allowed.txt 를 읽어 본문에 ALLOW 가 있는지 본다(azure/dr-switch 가 만든다).
#    주 레코드의 상태 확인을 "AWS 원본 정상 그리고 스위치 ALLOW"(계산형)로 바꾼다.
#    DR 중에는 DENY 로 두어, AWS가 살아나도 사람이 허락하기 전까지 AWS로 돌아가지 않게 한다(이중 쓰기 방지).
#    파일을 바꾼 뒤 반영까지 약 1~2분(30초 간격 3회)
#
# 리전 장애 알람(main-alarm.tf)은 그대로 AWS 원본 상태 확인을 본다. 감지 시각(T1)의 기준이 바뀌지 않는다

# 1. Azure 상태 확인: App Gateway 공인 IP로 직접 접속하고, Host · SNI 는 서비스 주소로 보낸다(인증서 · 리스너가 그 이름 기준)
resource "aws_route53_health_check" "azure" {
  count = var.azure_appgw_ip != null && var.dr_azure_health_check != null ? 1 : 0

  type          = "HTTPS"
  ip_address    = var.azure_appgw_ip
  fqdn          = local.fqdn.service
  port          = 443
  enable_sni    = true
  resource_path = var.dr_azure_health_check.path

  request_interval  = local.health_check.request_interval
  failure_threshold = local.health_check.failure_threshold

  tags = {
    Name = "${local.namespace}-healthcheck-azure"
  }
}

# 2-1. 스위치 상태 확인: 본문에 ALLOW 가 있으면 정상
resource "aws_route53_health_check" "switch" {
  count = var.dr_switch == null ? 0 : 1

  type          = "HTTPS_STR_MATCH"
  fqdn          = var.dr_switch.host
  port          = 443
  enable_sni    = true
  resource_path = var.dr_switch.path
  search_string = var.dr_switch.search_string

  request_interval  = local.health_check.request_interval
  failure_threshold = local.health_check.failure_threshold

  tags = {
    Name = "${local.namespace}-healthcheck-switch"
  }
}

# 2-2. 계산형: AWS 원본 그리고 스위치가 모두 정상일 때만 정상
resource "aws_route53_health_check" "aws_gate" {
  count = var.dr_switch == null ? 0 : 1

  type                   = "CALCULATED"
  child_health_threshold = 2
  child_healthchecks = [
    aws_route53_health_check.origin.id,
    aws_route53_health_check.switch[0].id,
  ]

  tags = {
    Name = "${local.namespace}-healthcheck-aws-gate"
  }
}

locals {
  # 주 · 보조 레코드에 붙일 상태 확인. 변수가 없으면 기존 값(origin / 없음) 그대로다
  dr_primary_health_check_id   = var.dr_switch == null ? aws_route53_health_check.origin.id : aws_route53_health_check.aws_gate[0].id
  dr_secondary_health_check_id = length(aws_route53_health_check.azure) == 0 ? null : aws_route53_health_check.azure[0].id
}
