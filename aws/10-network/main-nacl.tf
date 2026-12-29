#
# NACL (서브넷 단위 방화벽). 서브넷 종류마다 하나씩 둔다
# NACL은 응답을 자동으로 허용하지 않으므로 요청과 응답을 모두 적는다. 1024-65535는 응답이 돌아오는 포트다
# 적지 않은 접속은 모두 막힌다. 규칙 번호가 작은 것부터 본다
#
locals {
  nacl_cidr = {
    any         = "0.0.0.0/0"
    public      = "10.0.0.0/23"    # public-a, public-b
    app         = "10.0.10.0/23"   # app-a, app-b
    db          = "10.0.20.0/23"   # db-a, db-b
    cache       = "10.0.30.0/23"   # cache-a, cache-b
    azure       = "172.16.0.0/16"  # Azure VNet (VPN)
    azure_mysql = "172.16.20.0/28" # Azure MySQL 서브넷 (DB 복제)
  }

  nacl = {
    public = {
      subnet_ids = [aws_subnet.public_0.id, aws_subnet.public_1.id]

      ingress = {
        100 = { protocol = "tcp", from = 443, to = 443, cidr = local.nacl_cidr.any }    # CloudFront, Route 53 상태 확인 → ALB
        110 = { protocol = "tcp", from = 1024, to = 65535, cidr = local.nacl_cidr.app } # 파드 → ALB 응답
      }

      egress = {
        100 = { protocol = "tcp", from = 1024, to = 65535, cidr = local.nacl_cidr.any } # 사용자 응답, ALB → 파드 8080
      }
    }

    app = {
      subnet_ids = [aws_subnet.app_0.id, aws_subnet.app_1.id]

      ingress = {
        100 = { protocol = "-1", from = 0, to = 0, cidr = local.nacl_cidr.app }         # 노드 · 파드 · EKS 제어 영역 · VPC 엔드포인트
        110 = { protocol = "tcp", from = 0, to = 65535, cidr = local.nacl_cidr.azure }  # AKS 교차 감시
        120 = { protocol = "tcp", from = 1024, to = 65535, cidr = local.nacl_cidr.any } # ALB → 파드 8080, NAT · DB · Redis 응답
      }

      egress = {
        100 = { protocol = "-1", from = 0, to = 0, cidr = local.nacl_cidr.app }
        110 = { protocol = "tcp", from = 0, to = 65535, cidr = local.nacl_cidr.azure }
        120 = { protocol = "tcp", from = 443, to = 443, cidr = local.nacl_cidr.any }       # ECR, AWS API, GitHub
        130 = { protocol = "tcp", from = 1024, to = 65535, cidr = local.nacl_cidr.public } # 파드 → ALB 응답
        140 = { protocol = "tcp", from = 3306, to = 3306, cidr = local.nacl_cidr.db }      # 앱 → RDS
        150 = { protocol = "tcp", from = 6379, to = 6379, cidr = local.nacl_cidr.cache }   # 앱 → Redis
      }
    }

    db = {
      subnet_ids = [aws_subnet.db_0.id, aws_subnet.db_1.id]

      ingress = {
        100 = { protocol = "-1", from = 0, to = 0, cidr = local.nacl_cidr.db }                  # RDS 주 · 대기
        110 = { protocol = "tcp", from = 3306, to = 3306, cidr = local.nacl_cidr.app }          # 앱 → RDS
        120 = { protocol = "tcp", from = 1024, to = 65535, cidr = local.nacl_cidr.azure_mysql } # Azure MySQL → RDS 3306, 복귀 때 응답
      }

      egress = {
        100 = { protocol = "-1", from = 0, to = 0, cidr = local.nacl_cidr.db }
        110 = { protocol = "tcp", from = 1024, to = 65535, cidr = local.nacl_cidr.app }         # RDS → 앱 응답
        120 = { protocol = "tcp", from = 1024, to = 65535, cidr = local.nacl_cidr.azure_mysql } # 복제 응답, 복귀 때 RDS → Azure MySQL 3306
      }
    }

    cache = {
      subnet_ids = [aws_subnet.cache_0.id, aws_subnet.cache_1.id]

      ingress = {
        100 = { protocol = "-1", from = 0, to = 0, cidr = local.nacl_cidr.cache }      # Redis 기본 · 복제본
        110 = { protocol = "tcp", from = 6379, to = 6379, cidr = local.nacl_cidr.app } # 앱 → Redis
      }

      egress = {
        100 = { protocol = "-1", from = 0, to = 0, cidr = local.nacl_cidr.cache }
        110 = { protocol = "tcp", from = 1024, to = 65535, cidr = local.nacl_cidr.app } # Redis → 앱 응답
      }
    }
  }

  # 위 규칙을 "public-ingress-100" 같은 이름의 목록으로 편다
  nacl_rule = merge(flatten([
    for tier, acl in local.nacl : [
      for direction in ["ingress", "egress"] : {
        for number, rule in acl[direction] : "${tier}-${direction}-${number}" => {
          tier     = tier
          egress   = direction == "egress"
          number   = tonumber(number)
          protocol = rule.protocol
          from     = rule.from
          to       = rule.to
          cidr     = rule.cidr
        }
      }
    ]
  ])...)
}

resource "aws_network_acl" "this" {
  for_each = local.nacl

  vpc_id     = aws_vpc.this.id
  subnet_ids = each.value.subnet_ids

  tags = {
    Name = "${local.namespace}-nacl-${each.key}"
  }
}

resource "aws_network_acl_rule" "this" {
  for_each = local.nacl_rule

  network_acl_id = aws_network_acl.this[each.value.tier].id

  egress      = each.value.egress
  rule_number = each.value.number
  rule_action = "allow"
  protocol    = each.value.protocol
  from_port   = each.value.from
  to_port     = each.value.to
  cidr_block  = each.value.cidr
}

# 패킷이 너무 클 때 "줄여서 보내라"는 알림(ICMP 3/4). 막으면 VPN이나 인터넷 통신이 중간에 멈출 수 있다
resource "aws_network_acl_rule" "mtu_ingress" {
  for_each = local.nacl

  network_acl_id = aws_network_acl.this[each.key].id

  egress      = false
  rule_number = 200
  rule_action = "allow"
  protocol    = "icmp"
  icmp_type   = 3
  icmp_code   = 4
  cidr_block  = local.nacl_cidr.any
}

resource "aws_network_acl_rule" "mtu_egress" {
  for_each = local.nacl

  network_acl_id = aws_network_acl.this[each.key].id

  egress      = true
  rule_number = 200
  rule_action = "allow"
  protocol    = "icmp"
  icmp_type   = 3
  icmp_code   = 4
  cidr_block  = local.nacl_cidr.any
}