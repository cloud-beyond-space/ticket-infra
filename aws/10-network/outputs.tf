# 다른 계층은 terraform_remote_state로 읽는다
#   data.terraform_remote_state.network.outputs.subnet["app-a"].id
output "vpc" {
  value = {
    (local.vpc.name) = {
      id         = aws_vpc.this.id
      cidr_block = aws_vpc.this.cidr_block
    }
  }
}

output "subnet" {
  value = {
    (local.public_subnet[0].name) = { id = aws_subnet.public_0.id, cidr_block = aws_subnet.public_0.cidr_block }
    (local.public_subnet[1].name) = { id = aws_subnet.public_1.id, cidr_block = aws_subnet.public_1.cidr_block }
    (local.app_subnet[0].name)    = { id = aws_subnet.app_0.id, cidr_block = aws_subnet.app_0.cidr_block }
    (local.app_subnet[1].name)    = { id = aws_subnet.app_1.id, cidr_block = aws_subnet.app_1.cidr_block }
    (local.db_subnet[0].name)     = { id = aws_subnet.db_0.id, cidr_block = aws_subnet.db_0.cidr_block }
    (local.db_subnet[1].name)     = { id = aws_subnet.db_1.id, cidr_block = aws_subnet.db_1.cidr_block }
    (local.cache_subnet[0].name)  = { id = aws_subnet.cache_0.id, cidr_block = aws_subnet.cache_0.cidr_block }
    (local.cache_subnet[1].name)  = { id = aws_subnet.cache_1.id, cidr_block = aws_subnet.cache_1.cidr_block }
  }
}

output "rtb" {
  value = {
    (local.rtb.public.name) = { id = aws_route_table.public.id }
    (local.rtb.app.name)    = { id = aws_route_table.app.id }
    (local.rtb.data.name)   = { id = aws_route_table.data.id }
  }
}

output "natgw" {
  value = {
    (local.natgw.name) = { id = aws_nat_gateway.this.id }
  }
}

# 15-vpn에서 읽는다: Azure에서 오는 접속을 엔드포인트 보안 그룹에 허용할 때 쓴다
output "vpce" {
  value = {
    (local.vpce.secretsmanager.name) = {
      id                = aws_vpc_endpoint.secretsmanager.id
      security_group_id = aws_security_group.vpce.id
    }
    (local.vpce.s3.name) = {
      id = aws_vpc_endpoint.s3.id
    }
  }
}
