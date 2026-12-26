#
# 사용자가 올린 파일 (구성도: S3). AWS Backup이 백업한다 (main-backup.tf)
#
resource "aws_s3_bucket" "files" {
  bucket = "${local.namespace}-s3-${local.s3.files.name}"

  force_destroy = local.s3.files.force_destroy

  tags = {
    Name = "${local.namespace}-s3-${local.s3.files.name}"
  }
}

resource "aws_s3_bucket_public_access_block" "files" {
  bucket = aws_s3_bucket.files.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "files" {
  bucket = aws_s3_bucket.files.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# 잘못 덮어쓰거나 지운 파일을 되살릴 수 있게 한다
resource "aws_s3_bucket_versioning" "files" {
  bucket = aws_s3_bucket.files.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "files" {
  bucket = aws_s3_bucket.files.id

  rule {
    id     = "expire-old-versions"
    status = "Enabled"

    filter {}

    noncurrent_version_expiration {
      noncurrent_days = local.s3.files.noncurrent_days
    }
  }

  depends_on = [aws_s3_bucket_versioning.files]
}

# 이 버킷의 객체 변경 이벤트를 EventBridge 기본 이벤트 버스로 보낸다
# AWS Backup S3 연속 백업이 이 이벤트를 받는다 (받는 규칙은 AWS Backup이 직접 만든다). 끄면 연속 백업이 알림 없이 멈춘다
resource "aws_s3_bucket_notification" "files" {
  bucket = aws_s3_bucket.files.id

  eventbridge = true
}

# 버킷 안의 files/ 공간 (key)
resource "aws_s3_object" "files" {
  bucket  = aws_s3_bucket.files.id
  key     = "files/"
  content = ""
}