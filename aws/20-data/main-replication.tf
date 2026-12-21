#
# Azure Database for MySQL이 RDS에서 변경 내용을 받아 갈 때 쓰는 계정의 비밀번호 (기술 문서 4번 DB 복제).
# 여기서는 값만 만들어 Secrets Manager에 둔다. MySQL 계정은 deploy/aws/init-replication.sh 가 만든다.
# Azure 담당에게 전달할 때는 팀장이 콘솔에서 직접 꺼내 개인에게만 준다
#
resource "random_password" "replication" {
  length  = 32
  special = false
}

resource "aws_secretsmanager_secret" "replication" {
  name = local.replication.secret_name

  description             = "MySQL replication account used by Azure Database for MySQL (data-in replication)"
  recovery_window_in_days = local.secret.recovery_window_in_days

  tags = {
    Name = "${local.namespace}-secret-replication"
  }
}

resource "aws_secretsmanager_secret_version" "replication" {
  secret_id = aws_secretsmanager_secret.replication.id

  secret_string = jsonencode({
    username = local.replication.username
    password = random_password.replication.result
  })
}
