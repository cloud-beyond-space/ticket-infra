# Azure에서 터널을 거쳐 들어오는 접속 허용.
# 보안 그룹 자체는 아래 계층이 만들었고, 여기서는 규칙만 더한다 (규칙 하나 = 리소스 하나)

# DB 복제: Azure MySQL(복제 계정) → RDS 3306
resource "aws_vpc_security_group_ingress_rule" "db_azure_mysql" {
  security_group_id = local.db_sg_id

  description = "Azure MySQL data-in replication over VPN"
  ip_protocol = "tcp"
  from_port   = 3306
  to_port     = 3306
  cidr_ipv4   = local.azure.mysql_subnet_cidr
}