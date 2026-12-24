# 30-compute와 앱 배포 단계에서 읽는다: data.terraform_remote_state.data.outputs.db["main"].address
output "db" {
  value = {
    (local.db.name) = {
      address                = aws_db_instance.this.address
      port                   = aws_db_instance.this.port
      db_name                = aws_db_instance.this.db_name
      master_user_secret_arn = aws_db_instance.this.master_user_secret[0].secret_arn
      security_group_id      = aws_security_group.db.id
    }
  }
}

output "redis" {
  value = {
    (local.redis.name) = {
      primary_endpoint_address = aws_elasticache_replication_group.this.primary_endpoint_address
      port                     = aws_elasticache_replication_group.this.port
      security_group_id        = aws_security_group.redis.id
    }
  }
}

output "secret" {
  value = {
    backend = {
      name = aws_secretsmanager_secret.backend.name
      arn  = aws_secretsmanager_secret.backend.arn
    }
  }
}

# 파일 버킷 이름 · ARN
output "s3" {
  value = {
    (local.s3.files.name) = {
      bucket = aws_s3_bucket.files.bucket
      arn    = aws_s3_bucket.files.arn
    }
  }
}

# deploy/aws/init-replication.sh 에서 읽는다
output "replication" {
  value = {
    username    = local.replication.username
    secret_name = aws_secretsmanager_secret.replication.name
  }
}
