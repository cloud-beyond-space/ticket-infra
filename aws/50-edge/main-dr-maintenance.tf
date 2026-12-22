# DR 점검 페이지 (DR 팀 추가). var.dr_maintenance 가 null 이면 아무것도 만들지 않고 CloudFront도 그대로다
#   - 점검 HTML은 서울 밖(us-east-1) S3에 둔다. 서울 리전 장애 때도 CloudFront가 읽을 수 있어야 한다
#   - 원본(ALB)이 응답하지 않으면 CloudFront가 만든 502 · 504 대신 이 페이지를 보여 준다. 상태 코드는 503으로 바꿔 준다
#     (200이면 사용자 · 점검 스크립트가 정상으로 착각한다)
#   - 503은 기본으로 넣지 않는다. 앱이 정상 동작으로 503을 돌려주는 API(Redis 장애 시 예매 진행)가 있어,
#     넣으면 그 응답까지 HTML 점검 화면으로 바뀐다
#   - 파일 원본: 저장소의 dr/maintenance/index.html (Azure App Gateway 오류 페이지와 같은 파일)

locals {
  dr_maint_enabled = var.dr_maintenance != null
  dr_maint_key     = "maintenance/index.html"
}

resource "aws_s3_bucket" "dr_maintenance" {
  count    = local.dr_maint_enabled ? 1 : 0
  provider = aws.virginia
  bucket   = "${local.namespace}-dr-maintenance"

  tags = {
    Name = "${local.namespace}-dr-maintenance"
  }
}

resource "aws_s3_bucket_public_access_block" "dr_maintenance" {
  count                   = local.dr_maint_enabled ? 1 : 0
  provider                = aws.virginia
  bucket                  = aws_s3_bucket.dr_maintenance[0].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_object" "dr_maintenance" {
  count         = local.dr_maint_enabled ? 1 : 0
  provider      = aws.virginia
  bucket        = aws_s3_bucket.dr_maintenance[0].id
  key           = local.dr_maint_key
  source        = "${path.module}/../../dr/maintenance/index.html"
  etag          = filemd5("${path.module}/../../dr/maintenance/index.html")
  content_type  = "text/html; charset=utf-8"
  cache_control = "no-store"
}

# CloudFront만 읽는다 (OAC)
resource "aws_cloudfront_origin_access_control" "dr_maintenance" {
  count                             = local.dr_maint_enabled ? 1 : 0
  name                              = "${local.namespace}-dr-maintenance"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

data "aws_iam_policy_document" "dr_maintenance" {
  count = local.dr_maint_enabled ? 1 : 0

  statement {
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.dr_maintenance[0].arn}/*"]

    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = [aws_cloudfront_distribution.this.arn]
    }
  }
}

resource "aws_s3_bucket_policy" "dr_maintenance" {
  count    = local.dr_maint_enabled ? 1 : 0
  provider = aws.virginia
  bucket   = aws_s3_bucket.dr_maintenance[0].id
  policy   = data.aws_iam_policy_document.dr_maintenance[0].json

  depends_on = [aws_s3_bucket_public_access_block.dr_maintenance]
}

data "aws_cloudfront_cache_policy" "dr_maintenance" {
  count = local.dr_maint_enabled ? 1 : 0
  name  = "Managed-CachingDisabled"
}
