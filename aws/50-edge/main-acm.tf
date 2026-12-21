#
# ALB용 인증서 (서울). Ingress의 certificate-arn에 넣는다
#
resource "aws_acm_certificate" "origin" {
  domain_name       = local.fqdn.origin
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }

  tags = {
    Name = "${local.namespace}-acm-origin"
  }
}

resource "aws_route53_record" "origin_validation" {
  for_each = {
    for o in aws_acm_certificate.origin.domain_validation_options : o.domain_name => o
  }

  zone_id = aws_route53_zone.this.zone_id
  name    = each.value.resource_record_name
  type    = each.value.resource_record_type
  records = [each.value.resource_record_value]
  ttl     = 60

  allow_overwrite = true
}

resource "aws_acm_certificate_validation" "origin" {
  certificate_arn         = aws_acm_certificate.origin.arn
  validation_record_fqdns = [for r in aws_route53_record.origin_validation : r.fqdn]
}

#
# CloudFront용 인증서 (버지니아)
#
resource "aws_acm_certificate" "service" {
  provider = aws.virginia

  domain_name       = local.fqdn.service
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }

  tags = {
    Name = "${local.namespace}-acm-service"
  }
}

resource "aws_route53_record" "service_validation" {
  for_each = {
    for o in aws_acm_certificate.service.domain_validation_options : o.domain_name => o
  }

  zone_id = aws_route53_zone.this.zone_id
  name    = each.value.resource_record_name
  type    = each.value.resource_record_type
  records = [each.value.resource_record_value]
  ttl     = 60

  allow_overwrite = true
}

resource "aws_acm_certificate_validation" "service" {
  provider = aws.virginia

  certificate_arn         = aws_acm_certificate.service.arn
  validation_record_fqdns = [for r in aws_route53_record.service_validation : r.fqdn]
}
