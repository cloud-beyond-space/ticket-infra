output "resource_group" {
  value = {
    name = azurerm_resource_group.this.name
  }
}

output "network" {
  value = module.network
}

output "edge" {
  value = module.edge
}

output "platform_aks" {
  value = module.platform.aks
}

# k8s ConfigMap에 넣을 값: DB_HOST · REDIS_HOST · REDIS_PORT · Key Vault 이름 · backend 워크로드 ID
output "data" {
  value = {
    key_vault        = module.data.key_vault
    mysql            = module.data.mysql
    redis            = module.data.redis
    storage          = module.data.storage
    backend_identity = module.data.backend_identity
  }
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
    RG        = azurerm_resource_group.this.name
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

    # AWS에서 들어오는 요청의 출발지 대역(보안 그룹용). func: 동기화 함수 · mysql: 복제(Azure → RDS 3306) · user/system: AKS 노드
    azure_source_cidrs = {
      for k in ["func", "mysql", "user", "system"] : k => module.network.subnet[k].address_prefixes[0]
    }

    # Route 53 Resolver 전달 규칙: forward_zones 를 inbound_ip(53번 포트)로 보낸다
    dns_resolver = module.network.dns_resolver

    # 흐름 7 · 9 (함수 → Secrets Manager · S3): IAM OIDC provider와 역할 신뢰 정책에 쓰는 값
    #   issuer = provider URL(끝의 / 포함) · audience = aud 조건(integration_aws_federation 을 켜야 나온다) · subject = sub 조건
    function_to_aws = module.integration.aws_federation

    # 흐름 6 · 8 (Lambda → Key Vault · Blob): Lambda가 Entra 토큰으로 바꿀 때 쓰는 값. data_aws_identity 를 켜야 나온다
    #   tenant_id · audience(AWS 토큰의 aud) · identities.{key_vault|storage}.client_id · subjects(등록된 Lambda 역할 ARN)
    lambda_to_azure = module.data.aws_identity

    # Lambda가 쓰는 대상(이름은 사설 IP로 풀린다. dns_resolver 필요). Blob은 이 컨테이너에만 쓸 수 있다
    key_vault_uri  = module.data.key_vault.uri
    blob_endpoint  = module.data.storage.blob_endpoint
    blob_container = module.data.storage.sync_container

    # 동기화 약속(functions/README.md): 출처 표시 키 · Key Vault 쪽 비밀 이름 접두사 · Secrets Manager 쪽 접두사
    sync = module.integration.sync

    # 페일백(Azure → RDS data-out 복제) 때 RDS가 붙을 원본 호스트
    mysql_host = module.data.mysql.host
  }
}

# AWS Route 53 Resolver 전달 규칙의 대상 IP(DNS Private Resolver 인바운드 엔드포인트). 끄면 null
# AWS가 전달해야 하는 영역: vault.azure.net · vaultcore.azure.net · blob.core.windows.net · mysql.database.azure.com
output "dns_resolver_inbound_ip" {
  value = try(module.network.dns_resolver.inbound_ip, null)
}
