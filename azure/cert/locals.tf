locals {
  org     = "OverTheUniverse"
  project = "TicketService"

  location = "koreacentral"

  tags = {
    Organization = local.org
    Project      = local.project
    ManagedBy    = "Terraform"
  }

  # 인증서 전용 Key Vault. core의 Key Vault는 환경과 함께 지워지므로 인증서는 지우지 않는 이 스택에 둔다(리소스 그룹은 bootstrap-state가 만든 것을 쓴다)
  key_vault_cert = {
    name                = "kv-otu-ticket-cert" # 전역에서 유일, 3~24자
    resource_group_name = "${local.org}-${local.project}-rg-tfstate"
    sku_name            = "standard"

    soft_delete_retention_days = 90

    # 제거 보호는 한 번 켜면 끌 수 없다(지운 뒤 90일 동안 같은 이름을 못 쓴다). 실수로 지우는 것은
    # prevent_destroy 와 삭제 잠금으로 막고, 제거 보호는 운영 전환 때 켠다
    purge_protection_enabled = false

    # 이 스택을 처음 apply한 사람이 인증서를 넣고 관리한다. 갱신 워크플로의 역할은 global이 준다
    admin_role = "Key Vault Administrator"
  }

  # HTTPS 인증서(Let's Encrypt). 무료 · DV · DNS-01 검증
  #   도메인은 평소 AWS(CloudFront)를 가리키므로 HTTP-01은 쓸 수 없다. Route 53에 TXT(_acme-challenge.<도메인>)를 넣어 검증한다
  #   apply하는 곳에 그 TXT를 바꿀 수 있는 AWS 자격 증명이 있어야 한다(환경 변수 AWS_* 또는 프로필)
  #   갱신: 남은 기간이 min_days_remaining 보다 짧을 때 apply하면 새로 발급해 볼트에 새 버전으로 올린다
  #         .github/workflows/azure.cert.renew.yml 이 매일 apply한다(dns_provider = route53)
  tls_cert = {
    acme_server_url = "https://acme-v02.api.letsencrypt.org/directory"
    # 스테이징(시험용, 브라우저가 신뢰하지 않는다): https://acme-staging-v02.api.letsencrypt.org/directory

    common_name = "ticket.nyannyanpunch.cloud"
    key_type    = "2048" # RSA 2048. Application Gateway 리스너와 호환

    min_days_remaining = 30

    # DNS-01 검증 방식(lego DNS 공급자)
    #   exec    : scripts/acme-dns-manual.sh 가 넣어야 할 TXT를 cert/.acme-challenge 에 적고, Route 53 관리자가 손으로 넣는다.
    #             apply는 레코드가 보일 때까지 기다린다(최대 dns_wait_seconds). AWS 자격 증명이 필요 없다
    #   route53 : apply하는 곳의 AWS 자격 증명으로 TXT를 직접 넣고 지운다. 예약 실행으로 갱신을 자동화할 때 쓴다
    #             (AWS 팀이 이 TXT 레코드만 바꿀 수 있는 역할을 줘야 한다 → docs/https-letsencrypt.md)
    dns_provider     = var.dns_provider
    dns_wait_seconds = 86400

    # Key Vault 인증서 이름. core의 infra_appgw_tls.key_vault_secret_id 가 이 이름의 비밀을 가리킨다
    key_vault_certificate_name = "ticket-tls"
  }
}
