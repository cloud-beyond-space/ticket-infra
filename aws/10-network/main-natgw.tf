# Regional NAT Gateway: 서브넷 · EIP를 지정하지 않는다. AWS가 AZ별로 자동 확장한다
resource "aws_nat_gateway" "this" {
  vpc_id = aws_vpc.this.id

  availability_mode = local.natgw.availability_mode

  depends_on = [aws_internet_gateway.this]

  tags = {
    Name = "${local.namespace}-natgw-${local.natgw.name}"
  }
}
