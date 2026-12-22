# 장애 조치 뒤에는 같은 주소(ticket.<도메인>)로 Azure Application Gateway가 응답한다.
# 그쪽에도 이 이름의 인증서가 있어야 하므로, Azure 담당이 발급받을 때 필요한 DNS 검증 레코드를 여기에 둔다.
# 인증서를 갱신하면 값이 바뀐다
resource "aws_route53_record" "azure_acme_challenge" {
  count = var.azure_acme_challenge == null ? 0 : 1

  zone_id = aws_route53_zone.this.zone_id
  name    = "_acme-challenge.${local.fqdn.service}"
  type    = "TXT"
  ttl     = 60
  records = [var.azure_acme_challenge]
}
