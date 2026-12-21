# 도메인을 산 곳에 등록할 네임서버
output "name_servers" {
  value = aws_route53_zone.this.name_servers
}

output "fqdn" {
  value = local.fqdn
}

# 앱 매니페스트(k8s/overlays/eks-https)의 CERT_ARN 자리에 넣는다
output "acm" {
  value = {
    origin  = { arn = aws_acm_certificate_validation.origin.certificate_arn }
    service = { arn = aws_acm_certificate_validation.service.certificate_arn }
  }
}

output "cloudfront" {
  value = {
    (local.cloudfront.name) = {
      id          = aws_cloudfront_distribution.this.id
      domain_name = aws_cloudfront_distribution.this.domain_name
    }
  }
}

output "health_check" {
  value = {
    (local.health_check.name) = { id = aws_route53_health_check.origin.id }
  }
}
