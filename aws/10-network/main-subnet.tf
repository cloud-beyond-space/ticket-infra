#
# public0
#
resource "aws_subnet" "public_0" {
  vpc_id = aws_vpc.this.id

  cidr_block              = local.public_subnet[0].cidr_block
  availability_zone       = local.public_subnet[0].availability_zone
  map_public_ip_on_launch = local.public_subnet[0].map_public_ip_on_launch

  tags = merge(local.public_subnet[0].tags, {
    Name = "${local.namespace}-subnet-${local.public_subnet[0].name}"
  })
}

#
# public1
#
resource "aws_subnet" "public_1" {
  vpc_id = aws_vpc.this.id

  cidr_block              = local.public_subnet[1].cidr_block
  availability_zone       = local.public_subnet[1].availability_zone
  map_public_ip_on_launch = local.public_subnet[1].map_public_ip_on_launch

  tags = merge(local.public_subnet[1].tags, {
    Name = "${local.namespace}-subnet-${local.public_subnet[1].name}"
  })
}

#
# app0
#
resource "aws_subnet" "app_0" {
  vpc_id = aws_vpc.this.id

  cidr_block        = local.app_subnet[0].cidr_block
  availability_zone = local.app_subnet[0].availability_zone

  tags = merge(local.app_subnet[0].tags, {
    Name = "${local.namespace}-subnet-${local.app_subnet[0].name}"
  })
}

#
# app1
#
resource "aws_subnet" "app_1" {
  vpc_id = aws_vpc.this.id

  cidr_block        = local.app_subnet[1].cidr_block
  availability_zone = local.app_subnet[1].availability_zone

  tags = merge(local.app_subnet[1].tags, {
    Name = "${local.namespace}-subnet-${local.app_subnet[1].name}"
  })
}

#
# db0
#
resource "aws_subnet" "db_0" {
  vpc_id = aws_vpc.this.id

  cidr_block        = local.db_subnet[0].cidr_block
  availability_zone = local.db_subnet[0].availability_zone

  tags = {
    Name = "${local.namespace}-subnet-${local.db_subnet[0].name}"
  }
}

#
# db1
#
resource "aws_subnet" "db_1" {
  vpc_id = aws_vpc.this.id

  cidr_block        = local.db_subnet[1].cidr_block
  availability_zone = local.db_subnet[1].availability_zone

  tags = {
    Name = "${local.namespace}-subnet-${local.db_subnet[1].name}"
  }
}

#
# cache0
#
resource "aws_subnet" "cache_0" {
  vpc_id = aws_vpc.this.id

  cidr_block        = local.cache_subnet[0].cidr_block
  availability_zone = local.cache_subnet[0].availability_zone

  tags = {
    Name = "${local.namespace}-subnet-${local.cache_subnet[0].name}"
  }
}

#
# cache1
#
resource "aws_subnet" "cache_1" {
  vpc_id = aws_vpc.this.id

  cidr_block        = local.cache_subnet[1].cidr_block
  availability_zone = local.cache_subnet[1].availability_zone

  tags = {
    Name = "${local.namespace}-subnet-${local.cache_subnet[1].name}"
  }
}
