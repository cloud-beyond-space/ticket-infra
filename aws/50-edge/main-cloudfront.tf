resource "aws_cloudfront_distribution" "this" {
  enabled         = true
  comment         = "${local.namespace}-cloudfront-${local.cloudfront.name}"
  aliases         = [local.fqdn.service]
  price_class     = local.cloudfront.price_class
  is_ipv6_enabled = false # 장애 조치 레코드를 A 하나로만 둔다. AAAA까지 쓰면 Azure 쪽 IPv6도 필요하다
  web_acl_id      = aws_wafv2_web_acl.this.arn

  origin {
    origin_id   = "alb"
    domain_name = local.fqdn.origin

    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "https-only"
      origin_ssl_protocols   = ["TLSv1.2"]
    }
  }

  default_cache_behavior {
    target_origin_id       = "alb"
    viewer_protocol_policy = "redirect-to-https"

    allowed_methods = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
    cached_methods  = ["GET", "HEAD"]
    compress        = true

    cache_policy_id          = data.aws_cloudfront_cache_policy.this.id
    origin_request_policy_id = data.aws_cloudfront_origin_request_policy.this.id
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    acm_certificate_arn      = aws_acm_certificate_validation.service.certificate_arn
    ssl_support_method       = "sni-only"
    minimum_protocol_version = "TLSv1.2_2021"
  }

  tags = {
    Name = "${local.namespace}-cloudfront-${local.cloudfront.name}"
  }
}
