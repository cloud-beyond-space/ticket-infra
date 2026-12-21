# 공식 문서 NOTE: aws_route_table 안의 inline route와 aws_route 리소스를 함께 쓰지 않는다.
# 경로는 aws_route, 서브넷 연결은 aws_route_table_association으로 따로 둔다.

#
# public
#
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id

  tags = {
    Name = "${local.namespace}-rtb-${local.rtb.public.name}"
  }
}

resource "aws_route" "public" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.this.id
}

resource "aws_route_table_association" "public_0" {
  subnet_id      = aws_subnet.public_0.id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table_association" "public_1" {
  subnet_id      = aws_subnet.public_1.id
  route_table_id = aws_route_table.public.id
}

#
# app
#
resource "aws_route_table" "app" {
  vpc_id = aws_vpc.this.id

  tags = {
    Name = "${local.namespace}-rtb-${local.rtb.app.name}"
  }
}

resource "aws_route" "app" {
  route_table_id         = aws_route_table.app.id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.this.id
}

resource "aws_route_table_association" "app_0" {
  subnet_id      = aws_subnet.app_0.id
  route_table_id = aws_route_table.app.id
}

resource "aws_route_table_association" "app_1" {
  subnet_id      = aws_subnet.app_1.id
  route_table_id = aws_route_table.app.id
}

#
# data (DB · Redis) — 인터넷으로 나가는 경로 없음. Azure 경로는 VPN 단계에서 추가
#
resource "aws_route_table" "data" {
  vpc_id = aws_vpc.this.id

  tags = {
    Name = "${local.namespace}-rtb-${local.rtb.data.name}"
  }
}

resource "aws_route_table_association" "db_0" {
  subnet_id      = aws_subnet.db_0.id
  route_table_id = aws_route_table.data.id
}

resource "aws_route_table_association" "db_1" {
  subnet_id      = aws_subnet.db_1.id
  route_table_id = aws_route_table.data.id
}

resource "aws_route_table_association" "cache_0" {
  subnet_id      = aws_subnet.cache_0.id
  route_table_id = aws_route_table.data.id
}

resource "aws_route_table_association" "cache_1" {
  subnet_id      = aws_subnet.cache_1.id
  route_table_id = aws_route_table.data.id
}
