# Azure 서비스 주체 정보를 담을 그릇. 값은 Terraform에 넣지 않는다 (상태 파일에 남기지 않기 위해).
# apply 뒤 콘솔이나 CLI로 한 번 넣는다:
#   aws secretsmanager put-secret-value --secret-id ticketing/sync/azure --secret-string file://azure.json
resource "aws_secretsmanager_secret" "azure_credential" {
  name = local.azure_credential_secret.name

  description             = "Azure service principal used by the sync Lambdas (Key Vault, Blob)"
  recovery_window_in_days = local.azure_credential_secret.recovery_window_in_days

  tags = {
    Name = "${local.namespace}-secret-sync-azure"
  }
}
