resource "aws_db_subnet_group" "this" {
  name = "${local.namespace}-dbsubnet-${local.db.name}"

  subnet_ids = local.db.subnet_ids

  tags = {
    Name = "${local.namespace}-dbsubnet-${local.db.name}"
  }
}

resource "aws_db_parameter_group" "this" {
  name   = "${local.namespace}-dbparam-${local.db.name}"
  family = local.db.parameter_group.family

  parameter {
    name  = "require_secure_transport"
    value = local.db.parameter_group.require_secure_transport
  }

  parameter {
    name         = "gtid-mode"
    value        = local.db.parameter_group.gtid_mode
    apply_method = "pending-reboot"
  }

  parameter {
    name         = "enforce_gtid_consistency"
    value        = local.db.parameter_group.enforce_gtid_consistency
    apply_method = "pending-reboot"
  }

  tags = {
    Name = "${local.namespace}-dbparam-${local.db.name}"
  }
}

resource "aws_security_group" "db" {
  name   = "${local.namespace}-sg-db"
  vpc_id = local.vpc_id

  description = "RDS MySQL (3306 from app subnets)"

  tags = {
    Name = "${local.namespace}-sg-db"
  }
}

resource "aws_vpc_security_group_ingress_rule" "db_app_0" {
  security_group_id = aws_security_group.db.id

  ip_protocol = "tcp"
  from_port   = local.db.allow_access.port
  to_port     = local.db.allow_access.port
  cidr_ipv4   = local.app_cidr_blocks[0]
}

resource "aws_vpc_security_group_ingress_rule" "db_app_1" {
  security_group_id = aws_security_group.db.id

  ip_protocol = "tcp"
  from_port   = local.db.allow_access.port
  to_port     = local.db.allow_access.port
  cidr_ipv4   = local.app_cidr_blocks[1]
}

resource "aws_db_instance" "this" {
  identifier = "${local.namespace}-db-${local.db.name}"

  engine            = local.db.engine
  engine_version    = local.db.engine_version
  instance_class    = local.db.instance_class
  allocated_storage = local.db.allocated_storage
  storage_type      = local.db.storage_type
  storage_encrypted = local.db.storage_encrypted
  multi_az          = local.db.multi_az

  db_name  = local.db.db_name
  username = local.db.username

  # 마스터 비밀번호는 RDS가 만들어 Secrets Manager에 보관한다. 코드·state에 비밀번호가 남지 않는다
  manage_master_user_password = true

  db_subnet_group_name   = aws_db_subnet_group.this.name
  parameter_group_name   = aws_db_parameter_group.this.name
  vpc_security_group_ids = [aws_security_group.db.id]
  publicly_accessible    = false

  backup_retention_period = local.db.backup_retention_period
  skip_final_snapshot     = local.db.skip_final_snapshot
  deletion_protection     = local.db.deletion_protection
  apply_immediately       = true

  tags = {
    Name = "${local.namespace}-db-${local.db.name}"
  }
}
