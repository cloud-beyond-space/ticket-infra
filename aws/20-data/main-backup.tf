#
# AWS Backup (구성도: AWS Backup(RDS, S3))
# RDS: 자동 백업(연속) 7일 + 주기 백업(매주 스냅샷) 5년
# S3 : 자동 백업(연속) 7일
#
resource "aws_backup_plan" "rds" {
  name = "${local.namespace}-backupplan-${local.backup.rds.name}"

  # 자동 백업: 7일 안의 아무 시각으로 복구
  rule {
    rule_name                = "continuous"
    target_vault_name        = local.backup.vault_name
    schedule                 = local.backup.rds.continuous_schedule
    start_window             = local.backup.start_window
    completion_window        = local.backup.completion_window
    enable_continuous_backup = true

    lifecycle {
      delete_after = local.backup.rds.continuous_delete_after
    }
  }

  # 주기 백업: 매주 스냅샷, 5년 보관
  rule {
    rule_name         = "weekly"
    target_vault_name = local.backup.vault_name
    schedule          = local.backup.rds.weekly_schedule
    start_window      = local.backup.start_window
    completion_window = local.backup.completion_window

    lifecycle {
      delete_after = local.backup.rds.weekly_delete_after
    }
  }

  tags = {
    Name = "${local.namespace}-backupplan-${local.backup.rds.name}"
  }
}

resource "aws_backup_selection" "rds" {
  name         = "${local.namespace}-backupsel-${local.backup.rds.name}"
  iam_role_arn = local.backup.role_arn
  plan_id      = aws_backup_plan.rds.id

  resources = [
    aws_db_instance.this.arn,
  ]
}

resource "aws_backup_plan" "s3" {
  name = "${local.namespace}-backupplan-${local.backup.s3.name}"

  # 자동 백업: 7일 안의 아무 시각으로 복구
  rule {
    rule_name                = "continuous"
    target_vault_name        = local.backup.vault_name
    schedule                 = local.backup.s3.continuous_schedule
    start_window             = local.backup.start_window
    completion_window        = local.backup.completion_window
    enable_continuous_backup = true

    lifecycle {
      delete_after = local.backup.s3.continuous_delete_after
    }
  }

  tags = {
    Name = "${local.namespace}-backupplan-${local.backup.s3.name}"
  }
}

resource "aws_backup_selection" "s3" {
  name         = "${local.namespace}-backupsel-${local.backup.s3.name}"
  iam_role_arn = local.backup.role_arn
  plan_id      = aws_backup_plan.s3.id

  resources = [
    aws_s3_bucket.files.arn,
  ]
}