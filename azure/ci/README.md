# ci

GitHub Actions 워크플로 모음이다. 여기 있는 파일은 실행되지 않는다. 두 저장소의 `.github/`로 복사해야 동작한다.
예전 AWS 저장소(gallery-eks)의 워크플로 5개(apps.build, infra.core.deploy · review, infra.shared.deploy · review)와 같은 이름 · 구조이고, 인증만 Azure(OIDC)로 바꿨다.

## 어디에 두나

```text
ci/
├── ticket-infra/.github/            → cloud-beyond-space/ticket-infra 의 .github/
│   ├── workflows/
│   │   ├── infra.shared.review.yml    PR(azure/shared/**)        fmt · validate · tflint · trivy → plan → PR 댓글
│   │   ├── infra.shared.deploy.yml    main push(azure/shared/**) apply
│   │   ├── infra.core.review.yml      PR(azure/core/**, azure/bootstrap-argocd/**)  위와 같음 + dev · prod plan
│   │   ├── infra.core.deploy.yml      main push · 수동 실행      dev → prod 순서와 조건만 정한다
│   │   ├── infra.core.apply.yml       deploy가 부르는 재사용 워크플로(환경 하나의 apply + Argo CD)
│   │   ├── functions.review.yml       PR(azure/functions/**)        mvn verify(컴파일 · 단위 테스트 · 패키지)
│   │   ├── functions.deploy.yml       main push · 수동 실행      한 번 빌드 → dev → prod 순서와 조건만 정한다
│   │   └── functions.publish.yml      deploy가 부르는 재사용 워크플로(환경 하나의 함수 앱에 zip 배포)
│   └── scripts/
│       ├── core-ci.sh                 tfvars 만들기, 러너 IP 찾기, Key Vault 방화벽 열기 · 닫기
│       └── plan-comment.js            plan 출력을 잡 요약과 PR 댓글로
└── Ticket/.github/                  → cloud-beyond-space/Ticket 의 .github/
    └── workflows/
        └── apps.build.yml             main push(backend/**, frontend/**)  이미지 빌드 → overlay 태그 커밋
```

```bash
cp -r infra-azure/ci/ticket-infra/.github/. {ticket-infra 저장소}/.github/
cp -r infra-azure/ci/Ticket/.github/.       {Ticket 저장소}/.github/
```

워크플로는 Terraform 코드가 팀 저장소의 `azure/` 아래(`azure/shared`, `azure/core`, `azure/bootstrap-argocd`)에, 함수 코드가 `azure/functions`에 있다고 가정한다. 경로가 다르면 `paths`와 `WORKING_DIR` · `ARGOCD_DIR`을 고친다.
`bootstrap`(로컬 state)과 `global`(Entra 앱 등록 권한 필요)은 CI에 넣지 않았다. 사람이 한 번 실행한다.

## 먼저 되어 있어야 하는 것

1. `bootstrap` apply: state 저장소(Storage Account `ticketstatestorage`, 컨테이너 `tfstate`)
2. `global` apply: Entra 앱 + 서비스 주체 + 페더레이션 자격 증명 16개 + 구독 Owner. CI가 쓰는 ID는 전부 여기서 나온다
3. `terraform output github_actions`(global)의 `object_id`를 `infra_aks_admin_object_ids`에 추가한다(아래 `TFVARS_COMMON`).
   이 목록은 AKS 관리자이면서 Key Vault 관리자 역할 대상이다. 구독 Owner만으로는 Key Vault 비밀을 읽고 쓸 수 없고(데이터 평면), Argo CD 설치도 못 한다
4. 리소스 공급자 등록(구독에 한 번): `az provider register -n Microsoft.Communication`, `az provider register -n Microsoft.App`

## OIDC subject와 워크플로

`global/locals.tf`의 `github.subjects` 네 개가 저장소마다 등록돼 있다. 워크플로의 트리거 · environment가 이 문자열과 정확히 같아야 로그인된다. 와일드카드는 없다.

| subject (`repo:cloud-beyond-space/{저장소}:` 뒤) | 이 subject가 되는 잡 | 워크플로 |
|---|---|---|
| `pull_request` | PR 이벤트 + environment 없음 | infra.shared.review, infra.core.review 의 `plan` |
| `ref:refs/heads/main` | main push 또는 main에서 수동 실행 + environment 없음 | infra.shared.deploy, apps.build 의 `build` |
| `environment:dev` | `environment: dev` 잡 (브랜치 · 이벤트와 무관) | infra.core.apply, functions.publish (env = dev) |
| `environment:prod` | `environment: prod` 잡 | infra.core.apply, functions.publish (env = prod) |

functions.review와 functions.deploy의 `build` 잡은 Azure에 로그인하지 않는다(OIDC 토큰을 받지 않는다).

지키고 있는 규칙

- 잡에 `environment`를 쓰면 subject가 `environment:{이름}`으로 바뀐다. 그래서 PR plan 잡에는 environment를 쓰지 않는다(prod 승인 규칙이 plan에 걸리는 것도 피한다). PR plan은 저장소 수준 Secrets · Variables만 본다.
- `environment:` subject에는 브랜치가 없다. 어느 브랜치에서 수동 실행해도 로그인이 되므로, 워크플로에서 `github.ref == 'refs/heads/main'`으로 막고 environment 설정에서도 main만 허용한다.
- 재사용 워크플로(infra.core.apply)를 불러도 subject는 그대로다. 조직에서 OIDC subject 형식을 바꿨다면(customization) 달라진다. 확인 필요.
- fork PR은 Secrets를 못 받아 로그인할 수 없다. plan 잡은 같은 저장소의 브랜치에서 온 PR에만 돈다.
- `id-token: write`는 OIDC 토큰이 필요한 잡에만 준다. 워크플로 기본 권한은 `{}`(없음)다.

## 저장소 설정

### Secrets (두 저장소 모두, 저장소 수준)

| 이름 | 값 | 쓰는 곳 |
|---|---|---|
| `AZURE_CLIENT_ID` | global output `github_actions.client_id` | azure/login, `ARM_CLIENT_ID` |
| `AZURE_TENANT_ID` | global output `github_actions.tenant_id` | azure/login, `ARM_TENANT_ID` |
| `AZURE_SUBSCRIPTION_ID` | global output `github_actions.subscription_id` | azure/login, `ARM_SUBSCRIPTION_ID` |

세 값은 비밀번호가 아니라 식별자다. 유출돼도 등록된 subject의 GitHub 토큰이 없으면 로그인할 수 없다. 그래도 로그에 가려지도록 Secrets에 둔다.

### Secrets (ticket-infra만)

| 이름 | 값 |
|---|---|
| `TF_VAR_INFRA_VPN_SHARED_KEYS` | VPN 터널 PSK 2개. `{"t1":"…","t2":"…"}` 형식의 JSON 한 줄 |

- GitHub는 시크릿 이름의 대소문자를 구분하지 않는다. 워크플로가 이 값을 환경 변수 `TF_VAR_infra_vpn_shared_keys`로 넘긴다.
- 터널 IP(`infra_vpn_aws_tunnel_ips`)를 아직 넣지 않았으면 등록하지 않아도 된다. 값이 비어 있으면 넘기지 않는다.
- dev와 prod의 PSK가 다르면 environment(dev · prod)에 같은 이름으로 따로 등록한다. deploy는 environment 값을 쓴다. PR plan은 저장소 값만 보므로 그 환경의 plan에 `shared_key` 변경이 보일 수 있다(실제 apply와는 무관).

### Secrets (Ticket만, 선택)

| 이름 | 값 |
|---|---|
| `GITOPS_TOKEN` | main에 직접 push할 수 있는 토큰. 없으면 `GITHUB_TOKEN`을 쓴다 (아래 "apps.build") |

### Variables (ticket-infra, 저장소 수준)

| 이름 | 값 |
|---|---|
| `TFVARS_COMMON` | `azure/core/terraform.tfvars` 내용 전체 (`infra_aks_version`, `infra_aks_admin_object_ids` …) |
| `TFVARS_DEV` | `azure/core/env.dev.tfvars` 내용 전체 |
| `TFVARS_PROD` | `azure/core/env.prod.tfvars` 내용 전체 |
| `KEY_VAULT_ALLOWED_IPS` | (선택) 러너 말고 계속 허용할 공용 IP의 JSON 배열. 예: 로컬에서 apply하는 PC. 없으면 `[]` |

### Variables (Ticket, 선택)

| 이름 | 값 |
|---|---|
| `IMAGE_BUILDER` | `acr`(기본, `az acr build`) 또는 `docker`(러너에서 빌드 후 push) |

### Environments (ticket-infra)

`dev`, `prod` 두 개를 만든다. 이름이 subject에 그대로 들어가므로 철자 · 대소문자를 바꾸면 안 된다.

- Required reviewers: prod는 반드시, dev도 켜는 것을 권한다(아래 "주의").
- Deployment branches and tags: `main`만.
- Ticket 저장소에는 environment가 필요 없다(등록된 subject는 있지만 apps.build는 쓰지 않는다).

## tfvars를 CI에 넘기는 방법

`*.tfvars`는 저장소에 올리지 않고 `*.tfvars.example`만 있다. CI는 **저장소 변수(Variables)에 넣어 둔 내용으로 파일을 만든다**(`core-ci.sh tfvars`).

| | 저장소 변수 (선택한 방식) | env tfvars를 커밋 |
|---|---|---|
| 지금 규칙(`*.tfvars` 미커밋) | 그대로 유지 | `.gitignore`와 README를 바꿔야 한다 |
| 값 변경 리뷰 | PR에 안 보인다. 설정 화면에서 바꾸고 이력은 감사 로그뿐 | PR diff · plan 댓글로 리뷰된다 |
| 값 변경 시 plan · apply | 자동으로 안 돈다. 수동 실행해야 한다 | push로 자동 실행 |
| 로컬과의 차이 | 로컬 파일과 변수를 둘 다 고쳐야 한다(어긋날 수 있다) | 한 곳 |
| 공개 범위 | 저장소 쓰기 권한자만 | 저장소를 읽는 모두(object ID · AWS 터널 공용 IP 포함) |

env tfvars에 비밀은 없다(SKU · 개수 · 영역 · ASN). 그래서 장기적으로는 커밋하는 쪽이 리뷰하기 좋다. 지금은 저장소 규칙을 바꾸지 않으려고 변수 방식을 골랐다.
바꾸고 싶으면 파일을 커밋하고 변수 `TFVARS_*`를 지우면 된다. 스크립트는 변수가 비어 있으면 저장소의 파일을 그대로 쓴다. 비밀(PSK)은 어느 방식이든 Secrets에 둔다.

PR plan 잡은 environment를 쓰지 않으므로 `TFVARS_DEV` · `TFVARS_PROD`는 environment 변수가 아니라 저장소 변수여야 한다.

## Key Vault 방화벽

Key Vault는 공용 접근을 IP로 제한한다(`data_key_vault_allowed_ips`). terraform은 plan의 refresh 때부터 비밀을 읽으므로 러너 IP가 미리 허용돼 있어야 한다. 러너 IP는 실행마다 바뀌므로 어디에도 적어 두지 않는다.

1. `core-ci.sh runner-ip`: 러너 공용 IP를 찾아 `KEY_VAULT_ALLOWED_IPS` + 러너 IP 목록을 만든다
2. `core-ci.sh kv-open`: Key Vault가 이미 있으면 `az keyvault network-rule add`로 러너 IP를 넣고, 비밀 목록이 읽힐 때까지 기다린다(최대 3분). 첫 배포라 Key Vault가 없으면 건너뛴다
3. `terraform plan|apply … -var "data_key_vault_allowed_ips=[…]"`: 2에서 넣은 것과 같은 목록이라 `ip_rules` 차이가 나오지 않는다. 첫 배포에서는 이 값으로 Key Vault가 만들어진다
4. `core-ci.sh kv-close`(`if: always()`): 러너 IP를 뺀다

알아둘 것

- `-var`는 tfvars의 `data_key_vault_allowed_ips`를 통째로 덮어쓴다. 사람 PC IP를 유지하려면 `KEY_VAULT_ALLOWED_IPS` 변수에 넣는다. 넣지 않으면 CI가 apply할 때마다 그 IP가 빠진다.
- PR plan도 방화벽을 잠깐 연다(운영 리소스를 PR 워크플로가 건드린다). 싫으면 plan에 `-refresh=false`를 쓰는 방법이 있지만 실제 상태와의 차이를 못 본다.
- PR plan 두 개가 같은 환경에서 동시에 돌면 서로의 IP 규칙을 덮어써 한쪽이 403으로 실패할 수 있다. 다시 실행하면 된다.
- 확인 필요: Key Vault가 `ip_rules`를 `x.x.x.x/32`로 돌려줘 plan에 표기 차이가 보일 수 있다. 보이면 스크립트에서 `/32`를 붙여 맞춘다.

## 인증 흐름

- terraform(azurerm provider · backend): 환경 변수 `ARM_USE_OIDC=true`, `ARM_CLIENT_ID`, `ARM_TENANT_ID`, `ARM_SUBSCRIPTION_ID`. GitHub Actions 안에서는 provider가 러너의 OIDC 토큰을 직접 받아 온다(`id-token: write` 필요). apply가 길어져도 스스로 갱신한다.
- state 저장소: 액세스 키 조회 방식(구독 Owner가 키를 읽는다). `ARM_USE_AZUREAD`는 켜지 않았다. 켜려면 CI 주체에 state 컨테이너의 `Storage Blob Data Contributor`가 있어야 한다.
- az CLI(`azure/login`): Key Vault 방화벽, MySQL GTID 스크립트(`mysql-gtid.sh`, local-exec), kubelogin(`--login azurecli`)이 쓴다. shared 워크플로에는 az가 필요 없어 로그인 스텝이 없다.
- az CLI 세션은 로그인할 때 받은 GitHub 토큰(수명 약 5분)에 묶여 있다. 이미 받은 토큰은 한 시간쯤 쓸 수 있지만 새 대상의 토큰은 못 받는다. 그래서 Argo CD 스텝 직전에 다시 로그인한다.
  첫 배포처럼 apply가 길 때 `mysql-gtid.sh`가 만료에 걸릴 수 있다(확인 필요). 걸리면 워크플로를 다시 실행한다. 스크립트는 현재 값에서 이어서 올린다.

## apps.build (Ticket)

1. `build`(backend · frontend): `az acr build`로 `overtheuniverseticketservice.azurecr.io/ticketing-{앱}:{SHA 7자리}`를 만든다. 한쪽만 바뀌어도 둘 다 빌드해 태그를 맞춘다.
2. `update-manifest`: `k8s/overlays/aks/kustomization.yaml`의 `newTag` 두 곳을 그 SHA로 바꿔 main에 커밋한다. Argo CD(`k8s/argocd/ticket.yaml`, automated sync)가 이 커밋을 배포한다.

권한

- ACR: CI 주체가 구독 Owner라 `az acr build`(ACR Tasks 실행)와 push가 된다. 따로 줄 역할은 없다.
- 커밋: `update-manifest` 잡만 `contents: write`를 갖는다. main에 보호 규칙(필수 리뷰 · CODEOWNERS)이 있으면 `GITHUB_TOKEN`의 push는 거부된다. 그때는 `GITOPS_TOKEN`에 다음 중 하나를 넣는다.
  - GitHub App 설치 토큰(권장): App에 Contents 쓰기 권한을 주고 ruleset의 bypass 목록에 넣는다
  - Fine-grained PAT: 이 저장소 Contents 쓰기만, 보호 규칙을 우회할 수 있는 계정의 것. 만료 관리가 필요하다
  - 대안: 직접 push하지 않고 태그 변경 PR을 만든다. 승인 전까지 대기 클러스터가 새 이미지를 받지 못한다

다시 빌드되지 않는 이유 (셋 중 하나만으로도 충분하다)

1. 태그 커밋은 `k8s/**`만 바꾼다. 트리거의 `paths`는 `backend/**` · `frontend/**`다.
2. 커밋 메시지에 `[skip ci]`가 있다.
3. `GITHUB_TOKEN`으로 push한 커밋은 워크플로를 시작시키지 않는다. `GITOPS_TOKEN`(PAT · App)은 시작시키므로 1 · 2가 필요하다.

빌드 방식

- Dockerfile이 BuildKit 문법(`RUN --mount=type=cache`, `COPY --chmod`)을 쓴다. `az acr build`가 BuildKit으로 빌드하는지는 공식 문서에서 확인하지 못했다(확인 필요). 다단계 태스크(YAML)는 `DOCKER_BUILDKIT=1`로 켤 수 있다고 문서에 있다.
- 구독 종류에 따라 ACR Tasks가 막혀 있을 수 있다(`TasksOperationsNotAllowed`, `shared/locals.tf`의 purge 주석과 같은 제약).
- 둘 중 하나에 걸리면 저장소 변수 `IMAGE_BUILDER=docker`로 바꾼다. 러너에서 `docker build` 후 `az acr login`으로 push한다.

## functions (ticket-infra)

함수 코드(`azure/functions`, 이 저장소의 `infra-azure/functions`)를 빌드하고 함수 앱에 올린다. 함수 앱 · 앱 설정 · 역할은 `infra.core.*`(Terraform)가 만들고, 이 워크플로는 **코드만** 올린다.

1. `functions.review`(PR): `mvn -B verify`. 컴파일 · 단위 테스트 · 패키지까지 하고 함수 세 개(`KeyVaultToSecretsManager` · `BlobToS3` · `Failover`)가 패키지에 있는지 본다. Azure 로그인 · Secrets가 필요 없다.
2. `functions.deploy`(main push · 수동 실행): `build`가 zip 하나를 만들어 아티팩트로 올리고, `functions.publish`가 그 zip을 dev → (성공하면) prod에 올린다. 수동 실행은 고른 환경 하나만 한다.
3. `functions.publish`: 리소스 그룹 `OverTheUniverse-TicketService-{env}-rg-core`에서 이름이 `-func`로 끝나는 함수 앱을 찾아(끝 4자리가 apply마다 바뀐다) `az functionapp deployment source config-zip`으로 올린다. 그 환경에 함수 앱이 없으면 건너뛴다. 배포 뒤 함수 세 개가 보일 때까지 기다린다(최대 5분).

알아둘 것

- 배포 방식: Flex Consumption의 코드 앱은 패키지(zip) 배포를 쓴다. Microsoft 문서(Flex Consumption how-to)의 Java 절차가 `az functionapp deployment source config-zip --src <zip>`이고, `functions/README.md`의 수동 배포(방법 1)와 같은 명령이다. Java는 Maven이 만든 결과물을 그대로 올리므로 원격 빌드(`--build-remote`)를 쓰지 않는다. `Azure/functions-action`도 Flex Consumption을 지원하지만(OIDC면 `sku` 지정 불필요), 고정할 액션을 늘리지 않으려고 az CLI를 썼다.
- zip의 최상위에 `host.json`이 와야 한다. 그래서 `target/azure-functions/package/` **안에서** 묶는다. `local.settings.json`은 뺀다.
- `mvn -DfunctionAppName=package`의 이름은 스테이징 폴더 이름으로만 쓰인다. 실제 앱 이름은 `functions.publish`가 찾는다.
- 권한: CI 주체가 구독 Owner라 따로 줄 역할이 없다. 최소 권한으로 좁히려면 함수 앱 범위의 `Website Contributor`면 된다(Microsoft 문서 기준).
- 인증 · environment · 동시 실행 규칙은 `infra.core.*`와 같다: `environment: dev|prod`(승인 규칙 · subject), main이 아니면 `build`에서 멈춤, 같은 환경의 배포는 줄 세우고 취소하지 않는다.
- `infra.core.deploy`와 순서가 엮인다. 새 앱 설정이 필요한 코드는 Terraform(`azure/core`)이 먼저 적용돼야 동작하고, Event Grid 구독(`integration_event_subscription`)은 함수가 배포된 **뒤에** 켠다(`functions/README.md`의 "순서"). 두 워크플로는 서로 기다리지 않는다. 같은 PR에 둘 다 있으면 core apply가 끝난 뒤 functions.deploy를 수동으로 다시 실행한다.
- **`Failover` 함수는 배포만으로는 아무것도 하지 않는다.** 앱 설정 `FAILOVER_DRY_RUN`의 기본값이 `true`다. 실제 전환은 Terraform에서 `false`로 바꿔 apply해야 켜진다.
- 확인 필요: `config-zip`이 Flex Consumption + 관리 ID 방식 배포 저장소(`func-deploy` 컨테이너, 사용자 할당 ID)에서 OIDC 로그인만으로 되는지 실제로 돌려 보지 않았다. 배포 저장소(Storage)의 공용 접근이 막혀 있어도 되는지(패키지는 함수 앱이 자기 ID로 컨테이너에 쓴다)도 첫 실행에서 본다.
- 액션 고정: `actions/setup-java` v6, `actions/upload-artifact` v7, `actions/download-artifact` v8을 커밋 SHA로 고정했다(2026-12-18에 GitHub API의 태그 목록에서 확인한 SHA).

## 주의

- **병합하면 리소스가 생긴다.** 지금 Azure 리소스는 state 저장소만 남기고 내려가 있다. `infra.core.deploy`는 main에 `azure/core/**` 변경이 들어오면 dev → prod를 apply한다(VPN Gateway · AKS · MySQL 과금 시작). environment에 Required reviewers를 걸어 두거나, 준비될 때까지 `push` 트리거를 지우고 수동 실행만 쓴다.
- prod apply는 dev apply가 성공한 뒤에만 시작한다. 수동 실행은 고른 환경 하나만 한다.
- PR plan은 PR 브랜치의 코드(terraform · `.github/scripts`)를 구독 Owner 권한으로 실행한다. 저장소 쓰기 권한자를 믿는 구조다. 브랜치 보호와 CODEOWNERS로 관리한다.
- 대기 상태(Azure MySQL이 AWS RDS의 복제본)에서는 DB가 읽기 전용이다. 새 이미지가 배포되면서 `migrate` Job이 스키마를 바꾸려 하면 실패한다. 대기용 overlay는 앱 저장소 쪽에서 따로 다룬다.
- 액션은 커밋 SHA로 고정했다(주석이 태그). `azure/login`은 v2다. v2는 node20 런타임이라 러너에서 node20이 빠지면 v3(`a641126d1b8aa4d1fa005f4f92df94a3a4c4c906`, node24)로 올린다.
- 이 폴더의 워크플로는 actionlint로 검사하지 못했다(도구 없음). YAML 문법과 셸 스크립트 문법만 확인했다. 복사한 뒤 첫 PR에서 실제 동작을 확인한다.
