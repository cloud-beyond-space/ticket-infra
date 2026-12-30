# 도메인을 다른 곳(예: 가비아)에서 샀다면, apply 뒤 output "name_servers" 4개를 그곳의 네임서버로 등록한다.
# 이미 같은 이름의 호스팅 영역이 있으면 새로 만들지 말고 import 한다:
#   terraform import aws_route53_zone.this <호스팅 영역 ID>
resource "aws_route53_zone" "this" {
  name = var.domain

  tags = {
    Name = "${local.namespace}-zone-${replace(var.domain, ".", "-")}"
  }

  # 지우고 다시 만들면 네임서버가 바뀌어 도메인 산 곳에 다시 등록해야 한다
  lifecycle {
    prevent_destroy = true
  }
}