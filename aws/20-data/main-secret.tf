# 앱 계정 비밀번호. 사람이 정하지 않고 만들어서 Secrets Manager에만 둔다
#   DB_OWNER_PASSWORD: 스키마 소유자 ticketing (migrate Job)
#   DB_APP_PASSWORD  : API 서버 ticketing_app
#   REDIS_PASSWORD   : Redis AUTH 토큰
resource "random_password" "db_owner" {
  length  = 32
  special = false
}

resource "random_password" "db_app" {
  length  = 32
  special = false
}

resource "random_password" "redis" {
  length  = 32
  special = false
}

resource "aws_secretsmanager_secret" "backend" {
  name = local.secret.name

  recovery_window_in_days = local.secret.recovery_window_in_days

  tags = {
    Name = "${local.namespace}-secret-backend"
  }
}

resource "aws_secretsmanager_secret_version" "backend" {
  secret_id = aws_secretsmanager_secret.backend.id

  secret_string = jsonencode({
    DB_OWNER_PASSWORD = random_password.db_owner.result
    DB_APP_PASSWORD   = random_password.db_app.result
    REDIS_PASSWORD    = random_password.redis.result
  })
}
