#
# ALB 주소 (CloudFront의 원본, 상태 확인의 대상)
#
resource "aws_route53_record" "origin" {
  zone_id = aws_route53_zone.this.zone_id
  name    = local.fqdn.origin
  type    = "A"

  alias {
    name                   = data.aws_lb.ingress.dns_name
    zone_id                = data.aws_lb.ingress.zone_id
    evaluate_target_health = true
  }
}

#
# 리전 장애 감지 (기술 문서 3번). 서울 리전 밖에서 확인하므로 서울의 CloudWatch·SNS가 같이 죽어도 동작한다
#
resource "aws_route53_health_check" "origin" {
  type          = "HTTPS"
  fqdn          = local.fqdn.origin
  port          = 443
  resource_path = coalesce(var.dr_origin_health_path, local.health_check.path) # DR 팀: 값을 넣으면 DB 쓰기 가능 경로로 본다

  request_interval  = local.health_check.request_interval
  failure_threshold = local.health_check.failure_threshold

  tags = {
    Name = "${local.namespace}-healthcheck-${local.health_check.name}"
  }
}

#
# 장애 조치 레코드 (기술 문서 1번). 같은 이름에 주·보조 두 개를 둔다
#
# 주: CloudFront. CloudFront 별칭은 "대상 상태 평가"를 쓸 수 없어 상태 확인을 직접 연결한다
resource "aws_route53_record" "service_primary" {
  zone_id = aws_route53_zone.this.zone_id
  name    = local.fqdn.service
  type    = "A"

  set_identifier  = "aws-primary"
  health_check_id = local.dr_primary_health_check_id # 기본은 origin. dr_switch 를 넣으면 계산형(main-dr-gate.tf)

  failover_routing_policy {
    type = "PRIMARY"
  }

  alias {
    name                   = aws_cloudfront_distribution.this.domain_name
    zone_id                = aws_cloudfront_distribution.this.hosted_zone_id
    evaluate_target_health = false
  }
}

# 보조: Azure Application Gateway 공인 IP. 주 레코드의 상태 확인이 실패하면 이 값이 응답으로 나간다.
# DNS만 바뀐다. Azure 쪽 확장(노드, 파드, MySQL 승격)은 따로 진행한다
resource "aws_route53_record" "service_secondary" {
  count = var.azure_appgw_ip == null ? 0 : 1

  zone_id = aws_route53_zone.this.zone_id
  name    = local.fqdn.service
  type    = "A"
  ttl     = local.failover.ttl
  records = [var.azure_appgw_ip]

  set_identifier  = "azure-secondary"
  health_check_id = local.dr_secondary_health_check_id # 기본은 없음. dr_azure_health_check 를 넣으면 Azure 상태 확인(main-dr-gate.tf)

  failover_routing_policy {
    type = "SECONDARY"
  }
}
