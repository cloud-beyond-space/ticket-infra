# 함수 → AWS 인증(구성도 7 · 9번). AWS 액세스 키를 저장하지 않고 Entra 토큰을 AWS 임시 자격 증명으로 바꾼다
#   1. 함수가 관리 ID(azurerm_user_assigned_identity.func)로 "이 앱(App ID URI)을 대상으로 하는" 토큰을 받는다
#      (ManagedIdentityCredential, scope = "{App ID URI}/.default", clientId = AZURE_CLIENT_ID)
#   2. 그 토큰으로 AWS STS AssumeRoleWithWebIdentity 를 호출한다(RoleArn = AWS_ROLE_ARN)
#   3. AWS는 IAM OIDC provider(= 이 Entra 테넌트)의 공개 키로 서명을 검증하고, 역할 신뢰 정책의 aud · sub 조건을 본다
#
# 이 앱은 토큰의 "대상(audience)" 역할만 한다. 비밀번호 · 권한 · 리디렉션 URI가 없다
# global의 GitHub Actions 앱과 방향이 반대다(거기는 GitHub → Azure, 여기는 Azure → AWS)
#
# AWS 팀이 만들 것(값은 output aws_federation)
#   - IAM OIDC provider: URL = issuer, Audience(client ID) = audience
#   - IAM 역할 신뢰 정책: Principal.Federated = arn:aws:iam::{계정}:oidc-provider/sts.windows.net/{tenant}/
#       Action = sts:AssumeRoleWithWebIdentity
#       Condition.StringEquals  "sts.windows.net/{tenant}/:aud" = audience, "sts.windows.net/{tenant}/:sub" = subject
#     sub 조건을 빼면 이 테넌트의 다른 앱 · 관리 ID도 같은 audience 토큰으로 역할을 맡을 수 있으니 반드시 넣는다
#
# 만드는 순서
#   1. aws_federation.enabled = true 로 apply → output aws_federation 을 AWS 팀에 전달
#   2. AWS 팀이 OIDC provider · 역할을 만들고 역할 ARN을 알려 주면 aws.role_arn 에 넣고 다시 apply
#
# terraform 실행 주체에 앱 등록 권한이 필요하다(Entra 역할 Application Developer 이상, CI는 Graph Application.ReadWrite.OwnedBy)
# 구독 Owner(Azure RBAC)만으로는 부족하다

resource "azuread_application" "aws" {
  count = var.aws_federation.enabled ? 1 : 0

  display_name = "${local.namespace}-app-${local.aws_federation.name}"
  owners       = [data.azurerm_client_config.current.object_id]

  api {
    requested_access_token_version = local.aws_federation.access_token_version
  }

  # App ID URI는 아래 azuread_application_identifier_uri 가 관리한다. 빼면 다음 apply가 URI를 지운다(프로바이더 문서의 안내)
  lifecycle {
    ignore_changes = [identifier_uris]
  }
}

# App ID URI. api://{client id} 는 테넌트 정책과 무관하게 허용되는 기본 형식이다
# 앱 자신의 client_id를 참조하므로 azuread_application 안에 쓰지 않고 따로 만든다
resource "azuread_application_identifier_uri" "aws" {
  count = var.aws_federation.enabled ? 1 : 0

  application_id = azuread_application.aws[0].id
  identifier_uri = "api://${azuread_application.aws[0].client_id}"
}

# 테넌트에 서비스 주체가 있어야 이 앱을 대상으로 한 토큰이 발급된다(없으면 AADSTS500011)
# 확인 필요: 앱 역할 할당 없이(app_role_assignment_required = false) 관리 ID가 토큰을 받는 것은 Entra 기본 동작이지만
#   실제 발급은 배포 후 확인한다. AWS 블로그 예시는 앱 역할을 만들어 관리 ID에 할당한다
resource "azuread_service_principal" "aws" {
  count = var.aws_federation.enabled ? 1 : 0

  client_id = azuread_application.aws[0].client_id
  owners    = [data.azurerm_client_config.current.object_id]

  app_role_assignment_required = false
}
