resource "aws_elasticache_subnet_group" "this" {
  name = "${local.namespace}-cachesubnet-${local.redis.name}"

  subnet_ids = local.redis.subnet_ids

  tags = {
    Name = "${local.namespace}-cachesubnet-${local.redis.name}"
  }
}

resource "aws_security_group" "redis" {
  name   = "${local.namespace}-sg-redis"
  vpc_id = local.vpc_id

  description = "ElastiCache Redis (6379 from app subnets)"

  tags = {
    Name = "${local.namespace}-sg-redis"
  }
}

resource "aws_vpc_security_group_ingress_rule" "redis_app_0" {
  security_group_id = aws_security_group.redis.id

  ip_protocol = "tcp"
  from_port   = local.redis.allow_access.port
  to_port     = local.redis.allow_access.port
  cidr_ipv4   = local.app_cidr_blocks[0]
}

resource "aws_vpc_security_group_ingress_rule" "redis_app_1" {
  security_group_id = aws_security_group.redis.id

  ip_protocol = "tcp"
  from_port   = local.redis.allow_access.port
  to_port     = local.redis.allow_access.port
  cidr_ipv4   = local.app_cidr_blocks[1]
}

resource "aws_elasticache_replication_group" "this" {
  replication_group_id = "${local.namespace}-redis-${local.redis.name}" # 40자 이하
  description          = "Ticket service Redis (queue, seat hold, idempotency, rate limit)"

  engine               = local.redis.engine
  engine_version       = local.redis.engine_version
  node_type            = local.redis.node_type
  num_cache_clusters   = local.redis.num_cache_clusters
  parameter_group_name = local.redis.parameter_group_name
  port                 = local.redis.allow_access.port

  automatic_failover_enabled = local.redis.automatic_failover_enabled
  multi_az_enabled           = local.redis.multi_az_enabled
  at_rest_encryption_enabled = local.redis.at_rest_encryption_enabled
  transit_encryption_enabled = local.redis.transit_encryption_enabled
  auth_token                 = random_password.redis.result

  subnet_group_name  = aws_elasticache_subnet_group.this.name
  security_group_ids = [aws_security_group.redis.id]

  apply_immediately = true

  tags = {
    Name = "${local.namespace}-redis-${local.redis.name}"
  }
}
