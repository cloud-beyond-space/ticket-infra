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
      mode = "ZoneRedundant"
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

# 처음 시도한 azurerm 설정 리소스는 state에서만 빼고 Azure 값(ON)은 그대로 둔다
removed {
  from = azurerm_mysql_flexible_server_configuration.enforce_gtid_consistency

  lifecycle {
    destroy = false
  }
}
