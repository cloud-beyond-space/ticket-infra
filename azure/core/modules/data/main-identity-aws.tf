# AWS Lambda가 Azure에 쓸 때 쓰는 신분. 설정은 locals.tf 의 aws_identity 참고
#   흐름 6 Secrets Manager → Key Vault, 흐름 8 S3 → Blob (Lambda가 VPN을 건너와 Private Endpoint로 쓴다)
# 반대 방향(Key Vault · Blob → AWS)은 Function App의 관리 ID가 맡는다(integration 모듈)
#
# 비밀번호 없이 토큰을 바꿔 쓰는 방식(워크로드 ID 페더레이션). backend Pod(main-identity.tf)와 구조가 같고 발급자만 AWS다
#   1. Lambda가 리전 STS에 GetWebIdentityToken(Audience = api://AzureADTokenExchange, SigningAlgorithm = RS256)을 부른다
#   2. 받은 JWT를 Entra 토큰 엔드포인트에 client_assertion 으로 내고(client_id = output aws_identity 의 대상별 client_id) 액세스 토큰을 받는다
#   3. 그 토큰으로 Key Vault · Blob 을 부른다
#
# AWS 문서로 확인한 것 (IAM User Guide: Federating AWS identities to external services)
#   - 계정에서 먼저 켜야 한다: aws iam enable-outbound-web-identity-federation (기본 꺼짐)
#   - iss = 계정별 발급자 URL https://<고유 ID>.tokens.sts.global.api.aws (끝에 / 없음)
#   - sub = 토큰을 요청한 IAM 주체의 ARN. 역할 세션이면 세션 ARN(assumed-role)이 아니라 역할 ARN arn:aws:iam::<계정>:role/<이름>
#   - 서명은 ES384 · RS256 중 선택. Entra는 RS256만 지원하므로 Lambda 코드에서 반드시 RS256을 지정한다
#   - GetWebIdentityToken 은 STS 글로벌 엔드포인트에 없다. 리전 엔드포인트(sts.<리전>.amazonaws.com)로 부른다
#   - Lambda 역할에 sts:GetWebIdentityToken 권한이 필요하다(sts:IdentityTokenAudience 조건으로 audience를 묶을 수 있다)
# Entra 문서로 확인한 것 (Workload identity federation considerations)
#   - 사용자 할당 관리 ID에도 페더레이션 자격 증명을 붙일 수 있다(최대 20개). 발급자는 OIDC 검색 문서와 JWKS를 공개하면 된다
#   - issuer · subject 는 토큰의 iss · sub 와 글자 그대로 같아야 한다(와일드카드 없음, 대소문자 구분). 틀려도 생성은 되고 교환만 실패한다
#   - audience 는 하나만. 권장값 api://AzureADTokenExchange
#   - 만든 직후 몇 분은 교환이 실패할 수 있다(AADSTS70021). Lambda에 재시도를 둔다
# 확인 필요
#   - AWS 발급자 → 관리 ID 조합을 실제로 교환해 본 것은 아니다. 켠 뒤 Lambda에서 토큰 교환을 한 번 시험한다
#   - 역할에 경로(path)가 있을 때 sub 에 경로가 들어가는지. 실제 토큰을 디코드해 sub 를 보고 role_arns 에 그대로 넣는다
#   - Lambda가 VPC 안에 있으면 login.microsoftonline.com(공용)과 리전 STS로 나가는 길(NAT 또는 STS VPC 엔드포인트)이 있어야 한다
#
# 권한을 좁힌 방식
#   - 관리 ID를 대상별로 나눈다(key_vault · storage). 역할 ARN은 자기 대상의 ID에만 묶인다
#   - Blob 역할은 동기화 컨테이너에만 준다. 계정 전체에 주면 func-deploy(함수 배포 패키지)를 바꿔 함수 ID로 코드를 돌릴 수 있다
#   - Key Vault 역할은 볼트 전체다. Azure 전용 비밀(mysql-admin-password 등)도 읽고 덮어쓸 수 있다
#     더 좁히려면 동기화용 볼트를 따로 두거나 비밀마다 역할을 줘야 한다(결정 필요)
resource "azurerm_user_assigned_identity" "aws" {
  for_each = local.aws_identity_target

  name                = each.value.name
  resource_group_name = local.resource_group_name
  location            = local.location

  tags = merge(local.tags, {
    Name = each.value.name
  })
}

# Lambda 실행 역할 하나당 하나. 같은 관리 ID 아래에서는 프로바이더가 차례로 만든다(동시에 만들면 409)
resource "azurerm_federated_identity_credential" "aws" {
  for_each = local.aws_identity_credential

  name                      = "aws-lambda-${each.value.name}"
  user_assigned_identity_id = azurerm_user_assigned_identity.aws[each.value.target].id

  audience = [local.aws_identity.audience]
  issuer   = local.aws_identity.issuer
  subject  = each.value.arn
}

# 비밀을 만들고 덮어쓴다(읽기 포함). 범위는 볼트 하나
resource "azurerm_role_assignment" "aws_key_vault" {
  for_each = { for k, v in local.aws_identity_target : k => v if k == "key_vault" }

  scope                = azurerm_key_vault.this.id
  role_definition_name = each.value.role
  principal_id         = azurerm_user_assigned_identity.aws[each.key].principal_id
  principal_type       = "ServicePrincipal"
}

# 스토리지 계정은 키 · SAS가 꺼져 있어(main-storage.tf) 이 역할 없이는 쓸 수 없다. 범위는 동기화 컨테이너 하나
resource "azurerm_role_assignment" "aws_storage" {
  for_each = { for k, v in local.aws_identity_target : k => v if k == "storage" }

  scope                = azurerm_storage_container.this[local.storage.sync_container].id
  role_definition_name = each.value.role
  principal_id         = azurerm_user_assigned_identity.aws[each.key].principal_id
  principal_type       = "ServicePrincipal"
}
