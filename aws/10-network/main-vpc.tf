resource "aws_vpc" "this" {
  cidr_block           = local.vpc.cidr_block
  enable_dns_support   = local.vpc.enable_dns_support
  enable_dns_hostnames = local.vpc.enable_dns_hostnames

  tags = {
    Name = "${local.namespace}-vpc-${local.vpc.name}"
  }
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id

  tags = {
    Name = "${local.namespace}-igw-${local.igw.name}"
  }
}

# VPC 기본 SG의 규칙을 모두 비운다. 실수로 기본 SG를 쓰면 아무 통신도 안 되게 해서 보안 검사(tfsec) 경고를 막는다
resource "aws_default_security_group" "this" {
  vpc_id = aws_vpc.this.id

  tags = {
    Name = "${local.namespace}-sg-default"
  }
}
