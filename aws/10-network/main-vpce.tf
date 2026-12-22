resource "aws_vpc_endpoint" "s3" {
  vpc_id = aws_vpc.this.id

  service_name      = local.vpce.s3.service_name
  vpc_endpoint_type = local.vpce.s3.vpc_endpoint_type

  route_table_ids = [aws_route_table.app.id, aws_route_table.data.id]

  tags = {
    Name = "${local.namespace}-vpce-${local.vpce.s3.name}"
  }
}

resource "aws_security_group" "vpce" {
  name   = "${local.namespace}-sg-vpce"
  vpc_id = aws_vpc.this.id

  description = "Interface VPC endpoints (HTTPS from app subnets)"

  tags = {
    Name = "${local.namespace}-sg-vpce"
  }
}

# 공식 문서 NOTE: SG 안의 inline ingress/egress 대신 규칙 하나 = 리소스 하나
resource "aws_vpc_security_group_ingress_rule" "vpce_app_0" {
  security_group_id = aws_security_group.vpce.id

  ip_protocol = "tcp"
  from_port   = local.vpce.secretsmanager.allow_access.port
  to_port     = local.vpce.secretsmanager.allow_access.port
  cidr_ipv4   = local.vpce.secretsmanager.allow_access.cidr_blocks[0]
}

resource "aws_vpc_security_group_ingress_rule" "vpce_app_1" {
  security_group_id = aws_security_group.vpce.id

  ip_protocol = "tcp"
  from_port   = local.vpce.secretsmanager.allow_access.port
  to_port     = local.vpce.secretsmanager.allow_access.port
  cidr_ipv4   = local.vpce.secretsmanager.allow_access.cidr_blocks[1]
}

resource "aws_vpc_endpoint" "secretsmanager" {
  vpc_id = aws_vpc.this.id

  service_name        = local.vpce.secretsmanager.service_name
  vpc_endpoint_type   = local.vpce.secretsmanager.vpc_endpoint_type
  private_dns_enabled = local.vpce.secretsmanager.private_dns_enabled

  subnet_ids         = [aws_subnet.app_0.id, aws_subnet.app_1.id]
  security_group_ids = [aws_security_group.vpce.id]

  tags = {
    Name = "${local.namespace}-vpce-${local.vpce.secretsmanager.name}"
  }
}
