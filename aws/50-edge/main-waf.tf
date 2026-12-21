# CloudFront에 붙는 Web ACL (구성도: CloudFront Web ACL Global scope). 범위가 CLOUDFRONT면 버지니아에 만든다
resource "aws_wafv2_web_acl" "this" {
  provider = aws.virginia

  name  = "${local.namespace}-waf-${local.waf.name}"
  scope = "CLOUDFRONT"

  default_action {
    allow {}
  }

  # 흔한 웹 공격 패턴 (AWS 관리형 규칙)
  rule {
    name     = "aws-common"
    priority = 1

    override_action {
      none {}
    }

    statement {
      managed_rule_group_statement {
        vendor_name = "AWS"
        name        = "AWSManagedRulesCommonRuleSet"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${local.namespace}-waf-aws-common"
      sampled_requests_enabled   = true
    }
  }

  # 한 IP가 예매 오픈 때 요청을 쏟아붓는 것을 막는다
  rule {
    name     = "rate-limit"
    priority = 2

    action {
      block {}
    }

    statement {
      rate_based_statement {
        limit              = local.waf.rate_limit
        aggregate_key_type = "IP"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${local.namespace}-waf-rate-limit"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${local.namespace}-waf-${local.waf.name}"
    sampled_requests_enabled   = true
  }

  tags = {
    Name = "${local.namespace}-waf-${local.waf.name}"
  }
}
