# functions

Azure → AWS 방향 동기화 함수와 자동 장애 전환 함수다(Java 21, Azure Functions Flex Consumption). 함수 앱 · 플랜 · 관리 ID · 앱 설정은 `core/modules/integration`(Terraform)이 만들고, 이 폴더는 **코드만** 담는다.

| 함수 이름 | 트리거 | 하는 일 | 흐름 |
|---|---|---|---|
| `KeyVaultToSecretsManager` | Event Grid `Microsoft.KeyVault.SecretNewVersionCreated` | Key Vault 최신 값을 읽어 Secrets Manager에 쓴다 | 7 |
| `BlobToS3` | Event Grid `Microsoft.Storage.BlobCreated` · `BlobDeleted` | Blob을 스트림으로 읽어 S3에 올리거나 지운다 | 9 |
| `Failover` | HTTP `POST /api/failover` (Amazon SNS HTTPS 구독) | Azure MySQL 복제를 끊고 Argo CD를 활성 overlay로 바꾼다 | 2 · 4 |

반대 방향(흐름 6 · 8, AWS → Azure)은 AWS팀의 Lambda가 맡는다. 이 문서의 [되돌이 방지 약속](#되돌이loop-방지-약속)과 [비밀 이름 규칙](#비밀-이름-규칙-동기화-대상과-azure-전용)은 Lambda와 같이 지켜야 한다.
`Failover`는 [장애 전환 함수](#장애-전환-함수-failover)에 따로 적었다.

## 동작

```text
Key Vault / Blob ──이벤트──▶ Event Grid ──HTTPS(공용 엔드포인트)──▶ Function
                                                                    │
   ① 관리 ID 토큰(aud = TOKEN_AUDIENCE)  ◀── 함수 내부 토큰 엔드포인트 ─┤
   ② STS AssumeRoleWithWebIdentity       ──인터넷(NAT)──▶ sts.<리전>.amazonaws.com
   ③ Key Vault · Blob 읽기               ──Private Endpoint──▶ Azure
   ④ Secrets Manager · S3 쓰기           ──VPN──▶ AWS 인터페이스 엔드포인트
```

- 저장된 AWS 키가 없다. ①의 Entra 토큰을 ②에 내고 임시 자격 증명(기본 1시간)을 받는다. 만료가 가까워지면 SDK가 ① · ②를 다시 한다.
- 이벤트에는 이름 · URL만 있고 내용은 없다. 그래서 ③에서 다시 읽는다.
- 실패하면 예외를 그대로 던진다. Event Grid가 재시도하고, 끝내 실패하면 구독의 dead-letter로 간다.
- 로그에는 비밀 이름 · 버전 · 결과만 남는다. 값과 값의 해시는 남기지 않는다.

## 폴더

```text
functions/
├── pom.xml                         azure-functions-maven-plugin (Flex Consumption, Java 21)
├── host.json
├── local.settings.json.example     로컬 실행용 예시 (실제 값 없음)
└── src/main/java/com/ticketing/sync/
    ├── KeyVaultToSecretsManagerFunction.java   함수 진입점
    ├── BlobToS3Function.java                   함수 진입점
    ├── FailoverFunction.java                   함수 진입점(HTTP)
    ├── Env.java · EventGridEvents.java         앱 설정 · 이벤트 파싱
    ├── secret/SecretSync.java                  동기화 판단(되돌이 방지 · 멱등)
    ├── secret/SecretNameMapper.java            Key Vault 이름 <-> Secrets Manager 이름
    ├── secret/SecretScope.java                 동기화 대상 · Azure 전용 비밀 구분
    ├── blob/BlobSync.java                      동기화 판단(되돌이 방지 · 멱등)
    ├── failover/SnsMessage.java                SNS 본문 파싱 · 서명 대상 문자열
    ├── failover/SnsSignatureVerifier.java      서명 검증 · SNS 주소 확인
    ├── failover/AlarmFilter.java               토픽 · 경보 상태 · 시각으로 거르기
    ├── failover/FailoverRunner.java            한 번만 실행 · 단계 기록 · 이어 하기
    ├── failover/FailoverState.java             전환 기록(마커) JSON
    ├── failover/FailoverHandler.java           요청 한 건의 처리 순서 · 응답 코드
    ├── azure/                                  관리 ID, Key Vault · Blob 읽기, 마커 Blob, MySQL 복제 해제, Argo CD patch
    └── aws/                                    STS 자격 증명, Secrets Manager · S3 쓰기, SNS 인증서 · 구독 확정
```

판단 로직(`SecretSync` · `BlobSync` · `SecretNameMapper` · `SecretScope` · `failover/`)은 SDK와 분리돼 있고 단위 테스트가 있다. SDK를 부르는 부분(`azure/` · `aws/`)은 실제 환경에서만 확인할 수 있다.

## 앱 설정

Terraform(`integration` 모듈의 `app_settings`)에서 넣는다. 비밀 값은 하나도 없다.

| 이름 | 필수 | 예시 | 뜻 |
|---|---|---|---|
| `AZURE_CLIENT_ID` | 예 (이미 있음) | 관리 ID의 client ID | 어느 사용자 할당 관리 ID를 쓸지 |
| `KEY_VAULT_URI` | 예 | `https://<kv>.vault.azure.net/` | 읽을 Key Vault |
| `STORAGE_BLOB_ENDPOINT` | 예 | `https://<계정>.blob.core.windows.net/` | 읽을 Storage 계정 |
| `BLOB_SYNC_CONTAINER` | 아니오 (`assets`) | `assets` | 동기화할 컨테이너. 다른 컨테이너(`func-deploy` 등)의 이벤트는 건너뛴다 |
| `TOKEN_AUDIENCE` | 예 | `api://<App ID URI>` | AWS에 낼 Entra 토큰의 `aud`. AWS 역할 신뢰 정책의 `aud` 조건과 같아야 한다 |
| `AWS_ROLE_ARN` | 예 | `arn:aws:iam::<계정>:role/<역할>` | 수임할 역할 |
| `AWS_REGION` | 예 | `ap-northeast-2` | STS · Secrets Manager · S3 리전 |
| `AWS_SECRETS_ENDPOINT` | 예 | `https://<vpce-id>.secretsmanager.<리전>.vpce.amazonaws.com` | Secrets Manager 인터페이스 엔드포인트 |
| `AWS_S3_ENDPOINT` | 예 | `https://bucket.<vpce-id>.s3.<리전>.vpce.amazonaws.com` | S3 인터페이스 엔드포인트. 앞의 `bucket.`은 글자 그대로 쓴다 |
| `AWS_S3_BUCKET` | 예 | `<버킷 이름>` | 대상 버킷 |
| `SYNC_ORIGIN_TAG` | 아니오 (`origin`) | `origin` | 출처 표시 키 이름. 영숫자만 된다(Blob 메타데이터 키 규칙) |
| `AWS_SECRET_PREFIX` | 아니오 (빈 값) | `ticketing/` | Secrets Manager 이름 앞에만 붙는 접두사 |
| `KEYVAULT_SYNC_PREFIX` | 아니오 (빈 값) | `ticketing--` | 이 접두사로 시작하는 Key Vault 비밀만 보낸다. 빈 값이면 Azure 전용 이름을 뺀 전부. Terraform은 빈 값을 막는다 |

주의: Key Vault에는 Azure 전용 비밀(Azure MySQL · Redis 비밀번호)도 들어 있다. 무엇이 넘어가고 무엇이 넘어가지 않는지는 [비밀 이름 규칙](#비밀-이름-규칙-동기화-대상과-azure-전용)에 있다.
`Failover` 함수의 앱 설정은 [장애 전환 함수](#장애-전환-함수-failover)에 있다.

## Azure · AWS에 먼저 있어야 하는 것

Azure (Terraform)

- 함수 관리 ID에 Key Vault `Key Vault Secrets User` 역할(읽기). Blob은 이미 `Storage Blob Data Owner`가 있다.
- `TOKEN_AUDIENCE`로 쓸 App ID URI를 가진 Entra 앱 등록.
- Key Vault 시스템 토픽, 두 함수에 대한 Event Grid 구독(+ dead-letter). **코드 배포 뒤에** 만든다(아래 순서).

AWS (AWS팀)

- Entra 테넌트를 IAM OIDC provider로 등록하고, 역할 신뢰 정책에서 `aud` = `TOKEN_AUDIENCE`, `sub` = 관리 ID의 object(principal) ID로 제한.
- 역할 권한: `secretsmanager:GetSecretValue` · `CreateSecret` · `PutSecretValue` · `TagResource`, `s3:GetObject`(HeadObject) · `s3:PutObject` · `s3:DeleteObject`, 그리고 HeadObject가 403 대신 404를 돌려주도록 `s3:ListBucket`.
- Secrets Manager · S3 인터페이스 엔드포인트의 보안 그룹이 func 서브넷(172.16.40.0/24)의 443을 허용.

## 빌드

JDK 21과 Maven 3.9 이상이 필요하다.

```bash
cd infra-azure/functions
mvn test                 # 단위 테스트
mvn clean package        # target/azure-functions/<functionAppName>/ 에 배포 구조 생성
```

## 배포

앱 이름 끝 4자리는 `terraform apply`마다 바뀐다. `terraform output`으로 확인해서 넘긴다.

방법 1 — zip 배포 (권장. 앱 설정을 건드리지 않는다)

```bash
APP=<함수 앱 이름>
RG=<리소스 그룹 이름>

mvn clean package -DfunctionAppName=$APP
(cd target/azure-functions/$APP && zip -r ../../functions.zip . -x local.settings.json)
az functionapp deployment source config-zip --resource-group $RG --name $APP --src target/functions.zip

# 함수 세 개(KeyVaultToSecretsManager · BlobToS3 · Failover)가 보이면 성공
az functionapp function list --resource-group $RG --name $APP --query "[].name" -o tsv
```

CI로도 배포한다. `ci/ticket-infra/.github/workflows/functions.*.yml`이 PR에서 `mvn -B verify`를 돌리고, main에 들어오면 같은 zip을 dev → prod 순서로 방법 1과 같은 명령으로 올린다(`ci/README.md`).

방법 2 — Maven 플러그인

```bash
mvn clean package azure-functions:deploy -DfunctionAppName=$APP -DfunctionResourceGroup=$RG
```

플러그인은 앱이 없으면 새로 만들려고 한다. 이름 · 리소스 그룹을 틀리면 Terraform 밖의 리소스가 생기니 값을 확인하고 실행한다. Terraform이 만든 앱(관리 ID 방식 배포 저장소)에 플러그인이 설정을 덮어쓰지 않는지는 확인하지 못했다(**확인 필요**). 배포 뒤 `terraform plan`에 변경이 없는지 본다.

## 순서: 코드 배포 → Event Grid 구독

Event Grid 구독의 대상은 함수의 리소스 ID다. 함수가 배포돼 있어야 그 ID가 존재한다.

1. `terraform apply` — 함수 앱 · 앱 설정 · 역할 (구독은 끈 상태)
2. 이 폴더의 코드를 배포하고 `az functionapp function list`로 함수가 보이는지 확인
3. Terraform에서 구독을 켜고 다시 `apply`

구독 대상 리소스 ID

```text
<함수 앱 리소스 ID>/functions/KeyVaultToSecretsManager     # 이벤트: Microsoft.KeyVault.SecretNewVersionCreated
<함수 앱 리소스 ID>/functions/BlobToS3                      # 이벤트: Microsoft.Storage.BlobCreated, Microsoft.Storage.BlobDeleted
```

`BlobToS3` 구독에는 subject 필터 `/blobServices/default/containers/assets/`(begins with)를 걸어 다른 컨테이너의 이벤트를 아예 받지 않는 편이 좋다. 코드에서도 한 번 더 거른다.

## 되돌이(loop) 방지 약속

양쪽에 동기화가 있어서 아무 표시 없이 쓰면 같은 값이 끝없이 오간다. 두 겹으로 막는다: **출처 표시**와 **내용 비교**. 출처 표시가 빠져도 내용 비교에서 멈춘다.

비밀

| | 이 함수(Azure → AWS)가 하는 일 | Lambda(AWS → Azure)가 지켜야 하는 일 |
|---|---|---|
| 건너뛰기 | Key Vault 최신 버전의 태그 `origin=aws`면 건너뛴다 | Key Vault에 쓸 때 그 버전에 태그 `origin=aws`를 붙인다 |
| 내용 비교 | AWS 현재 값과 SHA-256이 같으면 건너뛴다 | Key Vault 현재 값과 같으면 건너뛴다 |
| 표시 남기기 | AWS 비밀에 태그 `origin=azure`, `origin-version=<버전 ID>`를 붙인다. 버전 ID는 Key Vault 버전(32자)과 같다 | 이벤트의 버전 ID가 `origin-version` 태그와 같을 때만 "Azure가 쓴 것"으로 본다 |

- AWS 태그는 비밀 단위라 한 번 붙으면 남는다. `origin=azure`만 보고 건너뛰면 그 뒤 AWS에서 직접 바꾼 값이 영영 넘어오지 않는다. 그래서 버전 ID까지 비교한다. (Key Vault 태그는 버전마다 따로라 이 문제가 없다.)
- 이벤트의 버전이 아니라 **최신 버전**을 읽는다. 이벤트 순서가 뒤바뀌어도 옛 값으로 덮어쓰지 않는다.
- 인증서가 관리하는 비밀(PFX)과 삭제된 비밀은 건너뛴다. Key Vault에는 삭제 이벤트가 없어서 삭제는 동기화되지 않는다.

이름 규칙 (`SecretNameMapper`). Lambda도 같은 규칙을 써야 한다.

```text
Key Vault  ticketing--prod--db-password   <->   Secrets Manager  [AWS_SECRET_PREFIX]ticketing/prod/db-password
```

Key Vault 이름은 영숫자와 `-`만 되므로 `/`를 `--`로 쓴다. 왕복이 깨지는 이름(`---`, 앞뒤 `-`, AWS 쪽의 `_ + = . @`)은 변환하지 않고 실패시킨다.

### 비밀 이름 규칙: 동기화 대상과 Azure 전용

Key Vault 하나에 두 종류의 비밀이 같이 있다. 이름으로 나눈다.

| 종류 | Key Vault 이름 | 누가 값을 정하나 | AWS와 오가나 |
|---|---|---|---|
| 동기화 대상 | `ticketing--`로 시작(= `KEYVAULT_SYNC_PREFIX`). 예: `ticketing--prod--jwt-secret` ↔ `ticketing/prod/jwt-secret` | 사람 · 앱(어느 쪽에서 바꿔도 반대쪽으로 간다) | 예 |
| Azure 전용 | 그 밖의 모든 이름. 지금 있는 것: `mysql-admin-password` · `db-owner-password` · `db-app-password` · `redis-password`. 앞으로 만드는 것은 `azure--`로 시작(예: `azure--mysql-failback-repl-password`) | Terraform(`core/modules/data/main-keyvault.tf`) · 운영 스크립트 | **아니오** |

왜 나누나

- Azure 전용 비밀은 Azure MySQL 계정 · Azure Redis의 실제 비밀번호다. AWS 값으로 덮어쓰면 AKS backend가 접속하지 못한다(계정 비밀번호는 Azure에서 `db-init` Job이 Key Vault 값으로 만든다. 복제로 넘어오지 않는다).
- Terraform이 값을 관리한다. 밖에서 바꾸면 다음 `apply`가 되돌려서 값이 계속 뒤집힌다.
- 지금 이름끼리는 겹치지 않는다. Terraform이 쓰는 네 이름은 `ticketing--`로 시작하지 않고, SecretProviderClass(`apps/ticket/k8s/overlays/aks/secretproviderclass.yaml`)의 `objectName`도 이 네 이름뿐이다. 그래서 Terraform · overlay의 이름은 바꾸지 않는다.

이 함수(Azure → AWS)가 막는 것 — `SecretScope`

- Azure 전용 이름(위 네 개와 `azure--*`)은 `KEYVAULT_SYNC_PREFIX` 설정과 무관하게 보내지 않는다. 값을 읽지도 않는다(`SKIPPED_AZURE_ONLY`).
- 접두사로 시작하지 않는 이름은 보내지 않는다(`SKIPPED_FILTERED`). Event Grid 구독의 subject 필터도 같은 접두사다(두 겹).
- `SecretNameMapper`는 양방향 모두 Azure 전용 이름 · 접두사 밖의 이름으로는 변환하지 않고 실패시킨다.
- `core/modules/data/locals.tf`의 `password`에 이름을 추가하면 `SecretScope.AZURE_ONLY_NAMES`에도 넣거나 `azure--`로 시작하게 한다.

Lambda(AWS → Azure)가 지켜야 하는 것 — 이 코드로는 막을 수 없다

- Lambda의 관리 ID는 볼트 전체에 `Key Vault Secrets Officer`다(Key Vault RBAC은 이름 접두사로 좁힐 수 없다). **어떤 이름이든 쓸 수 있으므로 Lambda 코드가 걸러야 한다.**
- Secrets Manager 이름이 `[AWS_SECRET_PREFIX]ticketing/`로 시작하는 비밀만 보낸다. 변환한 Key Vault 이름이 `ticketing--`로 시작하지 않으면 쓰지 않는다.
- 위 네 이름과 `azure--*`에는 절대 쓰지 않는다. RDS 계정 비밀번호를 Azure로 보내고 싶으면 `ticketing/…` 아래에 두고, Azure 계정 비밀번호와는 다른 비밀로 다룬다(두 DB의 계정 비밀번호는 서로 다르다).
- EventBridge 규칙 · IAM 정책도 `ticketing/*`로 좁힌다.

파일

| | 이 함수(Azure → AWS)가 하는 일 | Lambda(AWS → Azure)가 지켜야 하는 일 |
|---|---|---|
| 건너뛰기 | Blob 메타데이터 `origin=aws`면 건너뛴다 | Blob에 쓸 때 메타데이터 `origin=aws`를 붙인다 |
| 내용 비교 | S3 객체의 `srcetag` 메타데이터가 Blob ETag와 같거나, Blob Content-MD5가 S3 ETag와 같으면 건너뛴다 | 같은 방식으로 비교한다 |
| 표시 남기기 | S3 객체 메타데이터에 `origin=azure`, `srcetag=<Blob ETag>`를 붙인다 | S3 객체 메타데이터 `origin=azure`면 건너뛴다 |
| 삭제 | Blob이 다시 생겼으면 지우지 않는다. S3에 객체가 없으면 호출하지 않는다 | 대상이 없으면 호출하지 않는다 |

Blob · S3 메타데이터는 객체를 덮어쓰면 같이 바뀐다. 그래서 사람이 다시 올린 파일은 출처 표시가 없어지고 정상적으로 넘어간다.

## 장애 전환 함수 (Failover)

AWS가 내려가면 Azure를 주 사이트로 올리는 두 가지 동작을 자동으로 한다. 사람이 하는 같은 절차와 복귀 절차는 `docs/runbook-failover-failback.md`에 있다.

```text
Route 53 상태 확인(AWS ALB) 실패 ─▶ CloudWatch 경보(us-east-1) ─▶ SNS 토픽 ─HTTPS 구독─▶ Failover 함수
                                                                                            │
  ① STOP_REPLICATION  Azure MySQL: CALL mysql.az_replication_stop → az_replication_remove_master  ◀─┤ JDBC 3306/TLS (VNet)
  ② SWITCH_ARGOCD     Argo CD Application ticketing 의 path: k8s/overlays/aks-standby → k8s/overlays/aks ◀─┘ AKS API 443
                      (그 전에 root Application 의 자동 동기화를 끈다)
```

- ①이 끝나야 ②를 한다. 복제가 걸린 채로 backend · migrate가 쓰면 양쪽 데이터가 갈라진다.
- ②가 되면 Argo CD가 `migrate` Job을 만들고 backend를 0 → 2개로 올린다(`apps/ticket/k8s/overlays/aks-standby/README.md`).
- DNS를 Azure로 돌리는 것은 Route 53이 한다. 이 함수는 DNS를 건드리지 않는다.
- **되돌릴 수 없다.** 복제를 끊은 뒤 Azure에 쓰기가 생기면 RDS와 데이터가 갈라진다. 되돌리는 방법은 복귀(failback) 절차뿐이다.

### 안전장치

| # | 장치 | 내용 |
|---|---|---|
| 1 | 함수 키 | `authLevel = FUNCTION`. SNS 구독 주소에 `?code=<함수 키>`를 붙인다. 키가 없으면 함수까지 오지 않는다(401) |
| 2 | 서명 검증 | SNS 서명(SignatureVersion 1 = SHA1withRSA, 2 = SHA256withRSA)을 검증한다. `SigningCertURL`은 `https://sns.<리전>.amazonaws.com/….pem`이고 리전이 토픽 ARN의 리전과 같을 때만 내려받는다. 틀리면 403 |
| 3 | 토픽 허용 목록 | `FAILOVER_SNS_TOPIC_ARNS`에 없는 토픽은 서명을 보기 전에 403. 목록이 비어 있으면 전부 거부한다 |
| 4 | 구독 확인 | `SubscriptionConfirmation`은 허용한 토픽이고 서명이 맞고 `SubscribeURL`이 SNS 주소일 때만 확정한다 |
| 5 | ALARM만 | CloudWatch 경보 본문의 `NewStateValue`가 `ALARM`일 때만 전환한다. `OK` · `INSUFFICIENT_DATA`는 무시한다(**자동 복귀 없음**) |
| 6 | 경보 이름 · 시각 | `FAILOVER_ALARM_NAMES`를 주면 그 경보만 받는다. SNS `Timestamp`가 `FAILOVER_MAX_MESSAGE_AGE_MINUTES`보다 오래됐으면 버린다(재전송 방지) |
| 7 | 한 번만 | 마커 Blob(`failover-state/failover.json`)을 "없을 때만 만들기"로 만들고, 단계를 시작하기 전에 ETag 조건으로 잡는다. 동시에 온 호출은 하나만 실행하고, 끝난 뒤에 다시 온 ALARM(경보가 흔들림)은 아무것도 하지 않는다 |
| 8 | 이어 하기 | 단계마다 결과(DONE · FAILED, 끊은 시점의 `gtid_executed` 등)를 마커에 적는다. 실패하면 500으로 답해 SNS가 다시 보내게 하고, 다음 호출이 실패한 단계부터 잇는다. 단계 자체도 멱등이다(이미 끊긴 복제 · 이미 바뀐 경로는 그대로 성공) |
| 9 | dry-run | `FAILOVER_DRY_RUN`이 글자 그대로 `false`일 때만 실행한다. **기본은 dry-run**이고, 설정이 없거나 오타여도 dry-run이다 |

응답 코드(SNS 재시도 기준): 200 = 처리 · 무시, 400 = SNS 본문 아님, 403 = 토픽 · 서명 거부, 500 = 단계 실패(다시 보냄), 503 = 다른 호출이 실행 중(다시 보냄).
로그에는 SNS `MessageId` · 토픽 · 경보 이름 · 단계 결과만 남는다. 본문 · 서명 · 토큰 · 비밀번호는 남기지 않는다.

### 두 동작을 이렇게 하는 이유

| 동작 | 고른 방법 | 이유 | 있어야 하는 것 |
|---|---|---|---|
| 복제 해제 | JDBC로 `CALL mysql.az_replication_stop` · `az_replication_remove_master` (`mysql-replication-stop.sh`와 같은 프로시저) | 복제 해제는 ARM API가 없고 저장 프로시저뿐이다. 함수는 VNet 통합이라 MySQL 사설 IP에 바로 닿는다 | 관리자 비밀번호 Key Vault `mysql-admin-password`(함수 ID에 `Key Vault Secrets User`가 이미 있다), func 서브넷 → mysql 서브넷 3306(같은 VNet, NSG 없음), 사설 DNS 영역(VNet에 연결돼 있다) |
| Argo CD 전환 | AKS API로 Application CR을 merge-patch | Git commit 방식은 GitHub 쓰기 토큰(오래 사는 비밀)이 함수에 있어야 하고, GitHub 장애 · main 보호 규칙 · Argo CD 폴링(3분)에 묶인다. API 방식은 관리 ID 토큰만으로 되고 바로 반영된다 | 함수 ID에 argocd 네임스페이스 `applications` get · patch 권한(Role + RoleBinding), API 서버 주소 · 클러스터 CA(앱 설정), 함수 → API 서버 443(NAT로 공용 주소) |

API 방식의 대가: Git(`k8s/argocd/`의 파일 이름)과 클러스터가 잠시 어긋난다. root Application의 selfHeal이 자식을 Git 내용(대기)으로 되돌리므로 함수가 **root의 자동 동기화를 먼저 끈다**. 전환 뒤 사람이 Git을 활성으로 맞추고(`git mv` 두 번을 한 commit으로) root 자동 동기화를 다시 켠다(runbook 1.1).

### 앱 설정

| 이름 | 필수 | 기본값 | 뜻 |
|---|---|---|---|
| `FAILOVER_DRY_RUN` | 아니오 | `true` | `false`일 때만 실제로 실행한다 |
| `FAILOVER_SNS_TOPIC_ARNS` | 예 | (없음 = 전부 거부) | 허용할 SNS 토픽 ARN. 쉼표로 여러 개 |
| `FAILOVER_ALARM_NAMES` | 아니오 | (없음 = 토픽의 모든 경보) | 허용할 CloudWatch 경보 이름. 쉼표로 여러 개. 토픽을 다른 경보와 같이 쓰면 반드시 넣는다 |
| `FAILOVER_MAX_MESSAGE_AGE_MINUTES` | 아니오 | `60` | SNS `Timestamp` 허용 시간. SNS 재시도 기간보다 길어야 한다 |
| `FAILOVER_STATE_CONTAINER` · `FAILOVER_STATE_BLOB` | 아니오 | `failover-state` · `failover.json` | 마커 Blob 위치(`STORAGE_BLOB_ENDPOINT`의 계정). 동기화 컨테이너(`assets`)와 달라야 한다 |
| `FAILOVER_STEP_STALE_MINUTES` | 아니오 | `10` | RUNNING인 단계를 이 시간 뒤에는 죽은 것으로 보고 넘겨받는다 |
| `MYSQL_HOST` | 예 | | Azure MySQL FQDN(`<서버>.mysql.database.azure.com`) |
| `MYSQL_ADMIN_USER` · `MYSQL_ADMIN_PASSWORD_SECRET` | 아니오 | `mysqladmin` · `mysql-admin-password` | 관리자 계정과 비밀번호가 든 Key Vault 비밀 이름(`KEY_VAULT_URI`의 볼트) |
| `MYSQL_SSL_MODE` | 아니오 | `REQUIRED` | Connector/J `sslMode`. 인증서 이름까지 검증하려면 `VERIFY_IDENTITY` |
| `AKS_API_SERVER` | 예 | | `https://<AKS FQDN>:443` |
| `AKS_CA_CERT_BASE64` | 예 | | 클러스터 CA(`kube_config`의 `cluster_ca_certificate` 그대로). 비밀이 아니다 |
| `ARGOCD_NAMESPACE` · `ARGOCD_APPLICATION` · `ARGOCD_ROOT_APPLICATION` | 아니오 | `argocd` · `ticketing` · `root` | 바꿀 Application과 자동 동기화를 끌 root |
| `ARGOCD_STANDBY_PATH` · `ARGOCD_ACTIVE_PATH` | 아니오 | `k8s/overlays/aks-standby` · `k8s/overlays/aks` | 현재 경로가 대기일 때만 활성으로 바꾼다. 둘 다 아니면 건드리지 않고 실패한다 |

`MYSQL_*` · `AKS_*`가 없어도 서명 검증 · 구독 확정 · dry-run은 동작한다(dry-run 결과에 "확인 실패: 앱 설정이 없다"로 나온다).

### dry-run으로 확인하기

`FAILOVER_DRY_RUN`을 켠 채로(기본) 전 구간을 실제 SNS로 시험할 수 있다. dry-run은 마커를 만들지 않고, 두 단계의 **읽기 확인**(`SHOW REPLICA STATUS`, Application GET)만 한다. 그래서 연결 · 권한이 준비됐는지도 같이 알 수 있다.

1. 코드를 배포하고 함수 키를 얻는다. 키는 비밀이다. 화면 공유 · 채팅에 붙이지 않는다.

   ```bash
   az functionapp function keys list --resource-group $RG --name $APP --function-name Failover --query default -o tsv
   # 구독 주소: https://<앱 기본 호스트 이름>/api/failover?code=<키>
   ```

2. AWS팀이 SNS 토픽에 위 주소로 HTTPS 구독을 만든다. 함수가 `SubscriptionConfirmation`을 받아 스스로 확정한다. AWS 콘솔에서 구독 상태가 Confirmed인지 본다. Pending이면 함수 로그의 거부 사유(토픽 · 서명)를 본다.
3. AWS팀이 경보를 강제로 ALARM으로 바꾼다.

   ```bash
   aws cloudwatch set-alarm-state --region us-east-1 --alarm-name <경보 이름> \
     --state-value ALARM --state-reason "failover dry-run test"
   ```

4. 함수 로그(Application Insights)에서 확인한다.

   ```text
   [dry-run] 전환 조건 충족: 경보 <이름> = ALARM …
   [dry-run] 전환 기록: 없음(실행하면 새로 만든다)
   [dry-run] STOP_REPLICATION: 기록 PENDING / az_replication_stop · az_replication_remove_master 를 부른다. 현재 Source_Host=… IO=Yes SQL=Yes Seconds_Behind_Source=0
   [dry-run] SWITCH_ARGOCD: 기록 PENDING / root(root) 자동 동기화 켜짐 -> 끈다, ticketing 경로 k8s/overlays/aks-standby -> k8s/overlays/aks
   ```

   "확인 실패"가 보이면 그 단계의 설정 · 권한 · 경로를 고친다(MySQL 접속, AKS API 401 · 403 · 404).
5. 경보가 OK로 돌아가면 `건너뜀(IGNORE_STATE)`가 남는지 본다.
6. 실제로 켤 때: `FAILOVER_DRY_RUN = false`(Terraform `integration_failover.dry_run`)로 바꿔 apply한다. **그 뒤의 ALARM은 실제로 전환한다.** 켜기 전에 경보 조건을 AWS팀과 다시 확인한다.

복귀한 뒤 다시 자동 전환을 받으려면 마커 Blob을 지운다(runbook 3.2). 지우지 않으면 `ALREADY_COMPLETED`로 무시한다.

### AWS팀이 해야 하는 것

| # | 할 일 | 이유 |
|---|---|---|
| 1 | SNS 토픽에 **HTTPS 구독**을 만든다. 주소는 Azure팀이 안전한 경로로 준다(`https://<함수 앱>/api/failover?code=<함수 키>`). **Raw message delivery는 끈다** | 원본 전달을 켜면 서명 봉투가 없어 함수가 거부한다. 주소의 `code`는 비밀이다(SNS 구독 속성에서 보이므로 토픽 읽기 권한을 좁힌다) |
| 2 | 토픽 ARN과 경보 이름을 Azure팀에 준다 | `FAILOVER_SNS_TOPIC_ARNS` · `FAILOVER_ALARM_NAMES`에 넣는다. Route 53 상태 확인 지표의 경보는 us-east-1에 있어야 하므로 토픽도 us-east-1이다 |
| 3 | 이 토픽은 장애 전환 경보 전용으로 쓴다 | 같은 토픽에 다른 경보(RDS CPU 등)가 ALARM을 보내면 전환이 시작될 수 있다. 같이 써야 하면 경보 이름을 반드시 알려 준다 |
| 4 | **경보 조건을 DNS 장애 전환보다 엄격하게** 잡는다. 예: 상태 확인은 30초 간격 3회 실패로 DNS를 돌리더라도, 경보는 `HealthCheckStatus` 최솟값 < 1이 1분 주기로 5회 연속(5분)일 때만 ALARM. `TreatMissingData`는 `notBreaching` | DNS는 다시 돌리면 되지만 복제 해제는 되돌릴 수 없다. 잠깐의 흔들림으로 승격되면 안 된다. 수치는 예시이고 RTO 목표에 맞춰 정한다 |
| 5 | **DNS 자동 복귀를 막는다.** AWS 상태 확인이 다시 성공해도 Route 53이 스스로 AWS로 되돌리지 않게 한다(Route 53 ARC routing control, 또는 전환 뒤 primary 상태 확인을 반전 · 비활성화하고 사람이 푼다) | 전환 뒤의 RDS에는 Azure에서 생긴 데이터가 없다. DNS가 돌아가면 양쪽에 쓰기가 갈린다. 복귀는 runbook 3장 순서로 사람이 한다 |
| 6 | SNS 전달 정책의 재시도를 넉넉히 둔다(기본 정책으로도 된다). 전달 실패를 CloudWatch Logs로 남긴다(delivery status logging) | 함수는 실패하면 5xx로 답하고 다음 호출이 이어서 한다. 경보는 ALARM에 머무는 동안 다시 울리지 않으므로 SNS 재시도가 유일한 자동 재시도다 |
| 7 | 전환 조건에 Azure 쪽 상태 확인을 넣을지 정한다(선택) | Azure 상태 확인이 실패 중일 때는 전환해도 서비스가 안 된다. 대기 중 `/api/*`는 502이므로 `/`(frontend)로 본다 |

## 한계

- 5 GiB를 넘는 Blob은 실패한다(PutObject 한 번의 한도). 멀티파트가 필요해지면 추가한다.
- 삭제와 재업로드가 거의 동시에 일어나면 한쪽에만 파일이 남을 수 있다. 다음 업로드 때 다시 맞춰진다.
- 비활성(disabled) 비밀은 읽기가 403으로 실패해 dead-letter로 간다.
- 점(`.`)이 들어간 버킷 이름은 엔드포인트 인증서와 맞지 않을 수 있다(가상 호스트 방식 주소).
- Azure SDK · AWS SDK 내부 로그(SLF4J)는 바인딩을 넣지 않아 꺼져 있다. 함수 로그와 예외만 Application Insights로 간다.
- `Failover`: SNS는 15초 안에 응답이 없으면 실패로 보고 다시 보낸다. 콜드 스타트 + 두 단계가 15초를 넘으면 재시도가 오고, 그 재시도는 503(실행 중)이나 200(이미 끝남)을 받는다. 동작에는 문제가 없다. 줄이려면 HTTP 그룹에 always-ready 인스턴스를 1개 둔다(비용 발생).
- `Failover`: 복제 지연이 얼마든 끊는다. 끊기 직전 상태(`Seconds_Behind_Source`)와 `gtid_executed`를 마커에 남길 뿐이다. 원본에 닿지 않으면 지연은 NULL이고, 마지막으로 복제된 시점 이후의 데이터는 Azure에 없다.
- `Failover`: 전환 뒤의 확인(backend Ready, `/api/version`)과 동기화 방향 뒤집기(`BLOB_SYNC_DELETE` 등), 복제 경보 끄기는 하지 않는다. 사람이 runbook으로 한다.

## 확인 필요

실제 Azure · AWS에 붙여 보지 않은 부분이다. 첫 배포 때 확인한다.

- 관리 ID 토큰의 `iss` · `aud` · `sub`가 AWS 신뢰 정책과 맞는지. 토큰 버전(v1 / v2)에 따라 `iss` · `aud` 표기가 다르다. 처음 실패하면 토큰을 디코드해서 맞춘다.
- `SecretNewVersionCreated`가 인증서 비밀에도 발생하는지. 발생해도 코드에서 건너뛴다.
- Event Grid가 넘기는 Blob URL의 인코딩(한글 · 공백 이름). URL 인코딩된 이름은 풀어서 읽게 돼 있다.
- Flex Consumption에서 `mvn azure-functions:deploy`가 Terraform 설정과 충돌하지 않는지(위 방법 2).
- `Failover` — 아래는 모두 단위 테스트 밖이다. dry-run으로 먼저 본다.
  - 관리 ID 방식 저장소(`AzureWebJobsStorage__credential`)인 Flex Consumption 앱에서 함수 키가 만들어지고 `?code=`로 통과하는지.
  - 실제 SNS 메시지의 서명이 검증되는지(서명 규칙은 AWS 문서대로 구현했고, 테스트는 테스트용 키로 만든 서명으로 했다).
  - 함수(func 서브넷)에서 MySQL 사설 주소로 JDBC가 붙는지, 관리자 계정이 `az_replication_*`를 부를 수 있는지.
  - 관리 ID 토큰(대상 = AKS 서버 앱 ID)으로 API 서버가 인증하는지, Role + RoleBinding(대상 이름 = 관리 ID의 object ID)이 Azure RBAC 클러스터에서 먹는지.
  - root의 자동 동기화를 끈 뒤 자식 `ticketing`의 경로 patch가 유지되는지(되돌려지면 순서나 root 이름 설정이 틀린 것이다).
