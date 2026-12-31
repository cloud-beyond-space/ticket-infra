# sensitive = true: 공인 IP나 ID가 든 출력이다. 공개 Actions 로그에 값 대신 <sensitive> 로 찍힌다
#   값을 볼 때는 terraform output -json <이름>
output "resource_group" {
  value = {
    name = data.azurerm_resource_group.this.name
  }
}

output "network" {
  value = module.network

  sensitive = true
}

output "edge" {
  value = module.edge

  sensitive = true
}

output "platform_aks" {
  value = module.platform.aks

  sensitive = true
}

# k8s ConfigMap에 넣을 값: DB_HOST · REDIS_HOST · REDIS_PORT · Key Vault 이름 · backend 워크로드 ID
output "data" {
  value = {
    key_vault           = module.data.key_vault
    mysql               = module.data.mysql
    redis               = module.data.redis
    storage             = module.data.storage
    backend_identity    = module.data.backend_identity
    mysql_longterm_data = module.data.mysql_longterm_data
  }

  sensitive = true
}

output "integration" {
  value = module.integration
}

# Ingress 주석 appgw.ingress.kubernetes.io/appgw-ssl-certificate 의 값. 인증서(infra_appgw_tls)를 안 쓰면 null
output "appgw_ssl_certificate_name" {
  value = module.edge.appgw_ssl_certificate_name
}

# 복제 스크립트(modules/data/scripts/mysql-replication-*.sh)에 넘길 환경 변수
output "mysql_replication_env" {
  value = {
    RG        = data.azurerm_resource_group.this.name
    SERVER    = module.data.mysql.name
    KEY_VAULT = module.data.key_vault.name
  }
}

output "mysql_alert" {
  value = module.data.mysql_alert
}

# AWS 팀에 넘길 값 모음(비밀 없음). 꺼져 있는 기능의 값은 null 이다
#   terraform output -json aws_handoff
output "aws_handoff" {
  value = {
    # VPN: Customer Gateway IP 1개(public_ip) · AWS 정적 경로에 넣을 대역(azure_cidrs)
    vpn = module.network.vpn

    # AWS에서 들어오는 요청의 출발지 대역(보안 그룹용). func: 함수 서브넷 · mysql: 복제(Azure → RDS 3306) · user/system: AKS 노드
    azure_source_cidrs = {
      for k in ["func", "mysql", "user", "system"] : k => module.network.subnet[k].address_prefixes[0]
    }

    # Route 53 Resolver 전달 규칙: forward_zones 를 inbound_ip(53번 포트)로 보낸다
    dns_resolver = module.network.dns_resolver

    # 페일백(Azure → RDS data-out 복제) 때 RDS가 붙을 원본 호스트
    mysql_host = module.data.mysql.host
  }

  sensitive = true
}

# AWS Route 53 Resolver 전달 규칙의 대상 IP(DNS Private Resolver 인바운드 엔드포인트). 끄면 null
# AWS가 전달해야 하는 영역: mysql.database.azure.com
output "dns_resolver_inbound_ip" {
  value = try(module.network.dns_resolver.inbound_ip, null)
}
