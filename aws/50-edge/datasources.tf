data "aws_lb" "ingress" {
  tags = local.alb_tags
}

data "aws_cloudfront_cache_policy" "this" {
  name = local.cloudfront.cache_policy
}

data "aws_cloudfront_origin_request_policy" "this" {
  name = local.cloudfront.origin_request_policy
}
