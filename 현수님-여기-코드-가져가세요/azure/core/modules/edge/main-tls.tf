# Application Gateway HTTPS 준비. 설정은 locals.tf 의 tls 참고
#   게이트웨이 ID → (Key Vault Secrets User) → 인증서 Key Vault → ssl_certificate(이름: local.tls.certificate_name)
#   → Ingress 주석 appgw.ingress.kubernetes.io/appgw-ssl-certificate: <이름> → AGIC가 443 리스너를 만든다
#
# ssl_certificate 를 ignore_changes 에서 뺀 이유
#   - ignore_changes 는 생성 때는 적용되지 않고 변경 때만 적용된다. 넣어 두면 게이트웨이를 처음 만들 때만
#     인증서가 올라가고, 나중에 appgw_tls 를 채우거나 바꿔도 반영되지 않는다
#   - AGIC는 게이트웨이에 이미 있는 인증서를 지우지 않는다. Ingress의 spec.tls 로 만든 인증서를 기존 목록에
#     합쳐서 쓴다(AGIC pkg/appgw/certificates.go 의 MergeCerts). 그래서 Terraform이 올린 인증서가 유지된다
#   - 대신 Ingress에 spec.tls(Secret 인증서)를 쓰면 안 된다. AGIC가 올린 인증서를 Terraform이 다음 apply 때
#     지우려 하고, 리스너가 참조 중이라 실패한다. spec.tls 가 있으면 주석도 무시된다
#
# 인증서 Key Vault 에 닿는 경로
#   - privatelink.vaultcore.azure.net 영역이 이 VNet에 연결돼 있다(network 모듈). 볼트에 Private Endpoint가 있고
#     레코드가 그 영역에 있으면 사설 IP로 읽는다. 다른 영역에 레코드를 만들면 이름이 안 풀린다
#   - Application Gateway는 Key Vault의 신뢰할 수 있는 서비스다. 볼트 방화벽을 켠 경우
#     "신뢰할 수 있는 서비스 허용"(bypass = AzureServices)으로 읽는다
#     확인 필요: 문서는 이때 appgw 서브넷의 Microsoft.KeyVault 서비스 엔드포인트도 같이 안내한다
#   - 볼트가 공용 접근을 허용하면 따로 할 일이 없다
#
# 게이트웨이가 인증서를 못 읽으면 리스너가 비활성 상태가 된다(Advisor · Resource Health에 표시)

# Application Gateway의 관리 ID. 인증서를 안 써도 항상 만든다(나중에 붙이면 게이트웨이가 갱신된다)
resource "azurerm_user_assigned_identity" "appgw" {
  name                = "${local.namespace}-id-appgw"
  resource_group_name = local.resource_group_name
  location            = local.location

  tags = merge(local.tags, {
    Name = "${local.namespace}-id-appgw"
  })
}

# 볼트는 RBAC 권한 모델이어야 한다(액세스 정책 모델이면 볼트 쪽에서 비밀 Get 정책을 따로 준다)
# 역할이 퍼지는 데 몇 분 걸릴 수 있다. 게이트웨이 생성이 권한 오류로 실패하면 다시 apply 한다
resource "azurerm_role_assignment" "appgw_key_vault" {
  count = local.tls.enabled ? 1 : 0

  scope                = local.tls.key_vault_id
  role_definition_name = local.tls.role
  principal_id         = azurerm_user_assigned_identity.appgw.principal_id
  principal_type       = "ServicePrincipal"
}
