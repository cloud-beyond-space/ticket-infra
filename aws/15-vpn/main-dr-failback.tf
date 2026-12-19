# DR 복귀(역방향 복제) 경로 (DR 팀 추가)
# 복귀 때는 RDS가 Azure MySQL의 복제본이 되어 RDS 쪽에서 Azure 3306으로 접속한다(rds_set_external_source_with_auto_position)
# RDS 보안 그룹에는 아웃바운드 규칙이 하나도 없어서(Terraform이 기본 전체 허용을 지움) 이 접속이 막힌다
#   정방향(Azure → RDS)은 Azure가 접속하는 쪽이라 main-sg.tf 의 인바운드 규칙으로 된다(보안 그룹은 상태 저장이라 응답은 허용)
# 2026-12-19 역방향 복제 단독 시험에서 확인: Replica_IO_Running = Connecting 에서 멈춤
resource "aws_vpc_security_group_egress_rule" "db_to_azure_mysql" {
  security_group_id = local.db_sg_id

  description = "DR failback: RDS replicates from Azure MySQL over VPN"
  ip_protocol = "tcp"
  from_port   = 3306
  to_port     = 3306
  cidr_ipv4   = local.azure.mysql_subnet_cidr
}
