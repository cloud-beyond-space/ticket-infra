#
# Lambda 보안 그룹. 들어오는 접속은 없고 나가기만 한다
#   → Secrets Manager 엔드포인트, S3 게이트웨이 엔드포인트, VPN 너머 Azure Private Endpoint, NAT 너머 Entra ID 로그인
#
resource "aws_security_group" "sync" {
  name   = "${local.namespace}-sg-sync"
  vpc_id = local.vpc_id

  description = "Sync Lambdas (egress only)"

  tags = {
    Name = "${local.namespace}-sg-sync"
  }
}

resource "aws_vpc_security_group_egress_rule" "sync_https" {
  security_group_id = aws_security_group.sync.id

  description = "HTTPS to AWS endpoints, Azure private endpoints, Entra ID"
  ip_protocol = "tcp"
  from_port   = 443
  to_port     = 443
  cidr_ipv4   = "0.0.0.0/0"
}

#
# Azure Private Endpoint 이름 풀이.
# <이름>.vault.azure.net 은 공인 DNS에서 <이름>.privatelink.vaultcore.azure.net 으로 넘어간다.
# 그 이름을 VPC 안에서만 사설 IP로 답하게 해서, 요청이 인터넷이 아니라 VPN으로 가게 한다
#
resource "aws_route53_zone" "key_vault" {
  name = local.private_zone.key_vault

  vpc {
    vpc_id = local.vpc_id
  }

  tags = {
    Name = "${local.namespace}-zone-privatelink-keyvault"
  }
}

resource "aws_route53_record" "key_vault" {
  zone_id = aws_route53_zone.key_vault.zone_id
  name    = "${var.azure_key_vault_name}.${local.private_zone.key_vault}"
  type    = "A"
  ttl     = 300
  records = [var.azure_key_vault_private_ip]
}

resource "aws_route53_zone" "blob" {
  name = local.private_zone.blob

  vpc {
    vpc_id = local.vpc_id
  }

  tags = {
    Name = "${local.namespace}-zone-privatelink-blob"
  }
}

resource "aws_route53_record" "blob" {
  zone_id = aws_route53_zone.blob.zone_id
  name    = "${var.azure_storage_account_name}.${local.private_zone.blob}"
  type    = "A"
  ttl     = 300
  records = [var.azure_blob_private_ip]
}
