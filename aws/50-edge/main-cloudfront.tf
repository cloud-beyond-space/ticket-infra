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

    # DR 점검 페이지를 켜면 원본 무응답을 빨리 판단한다 (기본 10초 · 3회 → 3초 · 2회)
    connection_timeout  = var.dr_maintenance == null ? 10 : var.dr_maintenance.connection_timeout
    connection_attempts = var.dr_maintenance == null ? 3 : var.dr_maintenance.connection_attempts

    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "https-only"
      origin_ssl_protocols   = ["TLSv1.2"]
    }
  }

  # DR 점검 페이지 원본 (main-dr-maintenance.tf)
  dynamic "origin" {
    for_each = local.dr_maint_enabled ? [1] : []
    content {
      origin_id                = "dr-maintenance"
      domain_name              = aws_s3_bucket.dr_maintenance[0].bucket_regional_domain_name
      origin_access_control_id = aws_cloudfront_origin_access_control.dr_maintenance[0].id
    }
  }

  dynamic "ordered_cache_behavior" {
    for_each = local.dr_maint_enabled ? [1] : []
    content {
      path_pattern           = "/maintenance/*"
      target_origin_id       = "dr-maintenance"
      viewer_protocol_policy = "redirect-to-https"
      allowed_methods        = ["GET", "HEAD"]
      cached_methods         = ["GET", "HEAD"]
      compress               = true
      cache_policy_id        = data.aws_cloudfront_cache_policy.dr_maintenance[0].id
    }
  }

  dynamic "custom_error_response" {
    for_each = local.dr_maint_enabled ? toset(var.dr_maintenance.error_codes) : toset([])
    content {
      error_code            = custom_error_response.value
      response_code         = 503
      response_page_path    = "/${local.dr_maint_key}"
      error_caching_min_ttl = var.dr_maintenance.error_caching_min_ttl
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
