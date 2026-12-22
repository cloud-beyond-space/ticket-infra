# 메일 발송용 이메일 인증. apply 후 인증 메일의 링크를 눌러야 Verified가 된다
# 샌드박스 상태에서는 인증된 주소끼리만 보낼 수 있다
resource "aws_sesv2_email_identity" "this" {
  email_identity = local.ses.email

  tags = {
    Name = "${local.namespace}-ses-email"
  }
}
