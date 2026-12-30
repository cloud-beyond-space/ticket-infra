# Azure Database for MySQL Flexible Server. 위임된 서브넷에 사설 IP로 붙는다(공용 접근 없음). Amazon RDS에 대응한다
resource "azurerm_mysql_flexible_server" "this" {
  name                = local.mysql.name
  resource_group_name = local.resource_group_name
  location            = local.location

  version  = local.mysql.version
  sku_name = local.mysql.sku_name
  zone     = local.mysql.zone

  administrator_login    = local.mysql.administrator_login
  administrator_password = random_password.this["mysql-admin-password"].result

  delegated_subnet_id = var.subnet_id["mysql"]
  private_dns_zone_id = var.private_dns_zone_id["mysql"]

  backup_retention_days = local.mysql.backup_retention_days

  # 데이터를 다른 리전에 두지 않는다
  geo_redundant_backup_enabled = false

  storage {
    size_gb           = local.mysql.storage_size_gb
    auto_grow_enabled = true
  }

  dynamic "high_availability" {
    for_each = local.mysql.high_availability ? [1] : []

    content {
      # 운영 중에 켤 수 있는 것은 SameZone뿐이다. ZoneRedundant는 서버를 만들 때만 된다
      mode = "SameZone"
    }
  }

  tags = merge(local.tags, {
    Name = local.mysql.name
  })

  lifecycle {
    # 장애 조치(failover) 뒤 영역이 바뀌어도 되돌리지 않는다
    ignore_changes = [zone, high_availability[0].standby_availability_zone]
  }
}

resource "azurerm_mysql_flexible_database" "ticketing" {
  name                = local.mysql.database
  resource_group_name = local.resource_group_name
  server_name         = azurerm_mysql_flexible_server.this.name

  charset   = "utf8mb4"
  collation = "utf8mb4_0900_ai_ci"
}

# 복제(DR · 마이그레이션)를 위해 GTID를 켠다. RDS 쪽과 같은 값으로 맞춘다
# - gtid_mode는 OFF → OFF_PERMISSIVE → ON_PERMISSIVE → ON 한 단계씩만 바꿀 수 있다(바로 ON은 거부됨)
# - azurerm_mysql_flexible_server_configuration은 삭제할 때 값을 기본값(OFF)으로 되돌리는데,
#   ON → OFF는 한 번에 갈 수 없어 destroy가 실패한다
# 그래서 az CLI 스크립트로 단계별로 올리고, 삭제할 때는 아무것도 하지 않는다(서버와 함께 사라진다)
resource "terraform_data" "mysql_gtid" {
  triggers_replace = [azurerm_mysql_flexible_server.this.id, local.mysql.gtid]

  provisioner "local-exec" {
    command = "bash ${path.module}/scripts/mysql-gtid.sh"

    environment = {
      RG     = local.resource_group_name
      SERVER = azurerm_mysql_flexible_server.this.name
      TARGET = local.mysql.gtid
    }
  }

  depends_on = [azurerm_mysql_flexible_database.ticketing]
}

# 그 밖의 서버 파라미터(local.mysql.parameters). GTID와 달리 azurerm 설정 리소스를 그대로 쓴다
# - 둘 다 동적 파라미터이고 아무 값에서 아무 값으로 한 번에 바뀐다. 삭제할 때 기본값으로 되돌리는 동작도 그대로 성공한다
#   (gtid_mode 는 ON → OFF 를 한 번에 못 가서 destroy가 실패했다. 위 설명 참고)
# - GTID 스크립트 뒤에 실행한다. 스크립트(az CLI)는 프로바이더의 서버 잠금 밖이라, 같이 돌면 "서버가 다른 작업 중" 오류가 난다
#   리소스끼리는 프로바이더가 서버 단위로 잠가 차례로 처리한다
# - 테이블은 복제(덤프 복원) · Flyway가 만들므로 이 시점에는 아직 없다. GIPK는 테이블이 생기기 전에 꺼져 있어야 한다
# lower_case_table_names 는 Azure에서 서버 생성 뒤에 바꿀 수 없어 설정하지 않는다(기본 1). RDS 쪽을 1 로 맞춘다
resource "azurerm_mysql_flexible_server_configuration" "this" {
  for_each = local.mysql.parameters

  name                = each.key
  resource_group_name = local.resource_group_name
  server_name         = azurerm_mysql_flexible_server.this.name
  value               = each.value

  depends_on = [terraform_data.mysql_gtid]
}

# 처음 시도한 azurerm 설정 리소스는 state에서만 빼고 Azure 값(ON)은 그대로 둔다
removed {
  from = azurerm_mysql_flexible_server_configuration.enforce_gtid_consistency

  lifecycle {
    destroy = false
  }
}
