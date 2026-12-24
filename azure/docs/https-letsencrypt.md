# HTTPS 인증서를 Let's Encrypt로 바꾸는 방법

작성일 2026-12-18. 이 문서는 설계 문서다. 여기 나오는 명령 · 매니페스트 · 워크플로는 한 번도 실행하지 않았다. 공식 문서로 확인한 내용에는 출처 번호([L1] 등)를 붙였고, 확인하지 못한 내용은 "확인 필요"로 적었다.

## 1. 요약

지금은 App Service Certificate(유료, GoDaddy 발급)를 `bootstrap-state` 스택의 Key Vault `kv-otu-ticket-cert`에 두고 Application Gateway가 관리 ID로 읽는 구성을 계획하고 있다. 고객사가 인증서 비용을 더 줄이려면 Let's Encrypt(무료)로 바꿀 수 있다. Let's Encrypt 인증서는 수명이 90일(앞으로 45일까지 줄어든다)이라 사람이 갱신할 수 없고 자동화가 전제다. 이 프로젝트에서는 **매일 도는 예약 작업(GitHub Actions `schedule`)이 Route 53 TXT 레코드로 도메인을 증명(DNS-01)하고, 받은 인증서를 PFX로 바꿔 같은 Key Vault에 새 버전으로 넣는 방식(설계 B)**을 권한다. Application Gateway는 버전 없는 비밀 ID를 4시간마다 다시 읽으므로 `core`의 Terraform 코드는 바꾸지 않아도 된다.

고르는 기준

| 상황 | 선택 |
|---|---|
| 인증서 값(연 $69.99)보다 자동화를 만들고 지켜보는 품이 더 아깝다 | App Service Certificate 유지 |
| 인증서 비용을 0으로 만들고 싶다. 갱신 실패 알림을 받고 대응할 사람이 있다 | Let's Encrypt (이 문서) |
| 조직 검증(OV) · 확장 검증(EV) 인증서가 필요하다 | Let's Encrypt 불가. 유료 CA |
| 인증서 수명이 계속 줄어드는 흐름(2029년 47일)에 미리 대비하고 싶다 | Let's Encrypt처럼 완전 자동 갱신이 되는 방식 |

### 비용 비교

| 방식 | 인증서 값 | 수명 · 갱신 | 그 밖에 드는 것 |
|---|---|---|---|
| App Service Certificate (Standard) | 연 $69.99 | 1년 단위 결제. 인증서 한 장은 198일을 넘지 못한다 [M5]. 자동 갱신을 켜도 도메인 재검증이 필요할 수 있고 자동으로 되지 않는다 [M5] | Key Vault 사용료 |
| App Service Certificate (Wildcard) | 연 $299.99 | 위와 같다 | 위와 같다 |
| Let's Encrypt | $0 | 90일(기본 프로필). 2027-02-10 64일, 2028-02-16 45일 [L2] | Key Vault 사용료, 예약 작업 실행 비용(GitHub Actions 분 또는 AKS Pod), 만들고 지켜보는 사람의 시간 |
| ACM 내보내기 가능 공인 인증서 | 2026-12-18에 본 AWS 요금 페이지는 "No additional charge"로 적고 있다 [A2] | 확인 필요 | AWS에서 내보내 Azure Key Vault로 옮기는 자동화가 따로 필요하다 |

- App Service Certificate 금액은 이전에 Microsoft 요금 페이지에서 가져온 값이다. 이 문서를 쓰면서 다시 확인하지는 않았다(확인 필요).
- ACM 내보내기 인증서는 2025년 6월 출시 때 FQDN당 $15 · 와일드카드 $149였다고 알려져 있고, 지금 요금 페이지는 추가 요금이 없다고 적는다. 바뀐 날짜와 조건(내보내기 API 호출량 요금 등)은 확인하지 못했다(확인 필요). 무료가 맞다면 AWS 팀이 이미 쓰는 ACM에서 내보내는 것도 후보가 된다. 다만 인증서의 주인이 AWS 계정이 되므로 AWS 장애 때 갱신할 수 없다는 점은 같다.
- 절약되는 금액은 도메인 하나 기준 연 $69.99다. 이 금액만 보면 자동화를 만들 이유가 약하다. Let's Encrypt로 가는 실제 이유는 (1) 구매 · 도메인 재검증 같은 사람 손이 사라진다 (2) 도메인이 늘어도 비용이 늘지 않는다 (3) 어차피 모든 공인 인증서가 47일 이하로 줄어든다 [L3] 는 세 가지다.

## 2. Let's Encrypt와 ACME

- Let's Encrypt는 비영리 단체 ISRG가 운영하는 무료 공인 인증 기관(CA)이다. 발급 · 갱신을 ACME라는 프로토콜(RFC 8555)로만 한다. 사람이 웹 화면에서 신청하는 절차가 없다.
- ACME의 흐름: 클라이언트가 계정 키를 만들고 → 도메인에 대한 주문(order)을 내고 → CA가 낸 과제(challenge)를 풀어 도메인을 내가 관리한다는 것을 증명하고 → CSR을 보내 인증서를 받는다.
- 도메인 검증(DV) 인증서만 발급한다. 회사 이름이 들어가는 OV · EV 인증서는 없다. 브라우저 주소창의 자물쇠와 암호화 강도는 유료 DV 인증서와 같다.
- 수명과 프로필 [L3]

  | 프로필 | 수명 | 인증 재사용 기간 | 비고 |
  |---|---|---|---|
  | classic | 90일 | 30일 | 기본값. 프로필을 지정하지 않으면 이것이다 |
  | tlsserver | 45일 | 7시간 | 선택. 2026-05-13부터 45일 [L2] |
  | shortlived | 160시간(약 6일) | 7시간 | 선택 |

- 앞으로의 일정 [L2]: classic 프로필이 2027-02-10에 64일(인증 재사용 10일), 2028-02-16에 45일(인증 재사용 7시간)로 줄어든다. 업계 규칙(CA/Browser Forum)도 2027-03-15부터 100일, 2029-03-15부터 47일로 상한을 낮춘다 [L3]. Let's Encrypt만의 일이 아니고 App Service Certificate를 포함한 모든 공인 인증서에 해당한다.
- 갱신 시점: Let's Encrypt는 "수명의 약 3분의 2가 지났을 때" 갱신하라고 권한다. 60일마다 같은 고정 주기는 45일 인증서에서 동작하지 않는다 [L2]. 그래서 이 문서의 예시는 "남은 기간이 전체 수명의 1/3보다 짧으면 갱신"으로 쓴다(90일 인증서면 30일 남았을 때).
- 만료 알림 메일은 오지 않는다. 만료 감시는 직접 만들어야 한다(6절). (Let's Encrypt가 2025년에 만료 알림 메일을 끝냈다고 알고 있으나 이 문서를 쓰면서 공식 글을 다시 확인하지는 않았다. 확인 필요)
- 발급 한도(운영 환경) [L1]

  | 한도 | 값 | 이 프로젝트에서의 의미 |
  |---|---|---|
  | 등록 도메인당 새 인증서 | 7일에 50장 | `nyannyanpunch.cloud` 전체가 공유한다. 넉넉하다 |
  | 같은 이름 묶음의 인증서(중복) | 7일에 5장 | **가장 먼저 걸리는 한도.** 테스트를 운영 환경에 반복하거나 클러스터를 지웠다 만들 때마다 새로 발급하면 걸린다 |
  | 계정당 새 주문 | 3시간에 300건 | 해당 없음 |
  | 이름당 검증 실패 | 계정마다 1시간에 5회 | DNS 권한이 잘못된 채 재시도를 반복하면 걸린다 |
  | IP당 새 계정 | 3시간에 10개 | 실행할 때마다 계정을 새로 만드는 방식이면 주의 |

  ARI(ACME Renewal Information)로 조율한 갱신은 모든 한도에서 빠진다 [L1]. 테스트는 한도가 훨씬 큰 스테이징 환경(`https://acme-staging-v02.api.letsencrypt.org/directory`)에서 한다. 스테이징 인증서는 브라우저가 신뢰하지 않는다.

## 3. 도메인 증명: HTTP-01은 안 되고 DNS-01을 쓴다

### HTTP-01이 맞지 않는 이유

HTTP-01은 Let's Encrypt가 `http://ticket.nyannyanpunch.cloud/.well-known/acme-challenge/<토큰>`을 80번 포트로 읽어 가는 방식이다 [L4]. 이 요청은 DNS가 가리키는 곳으로 간다. 평소에 이 도메인은 AWS(CloudFront/ALB)를 가리키고 대기 중인 Azure에는 트래픽이 오지 않는다. 그래서 Azure 쪽 클러스터가 토큰 파일을 들고 있어도 Let's Encrypt는 AWS로 가서 404를 받는다. 전환(failover)이 일어난 뒤에야 HTTP-01이 통하는데, 그때는 이미 HTTPS가 필요한 시점이라 늦다. Microsoft의 "AGIC + Let's Encrypt" 안내 글은 HTTP-01 예시라서 [M3] 이 구성에는 그대로 쓸 수 없다.

### DNS-01이 맞는 이유

DNS-01은 `_acme-challenge.<도메인>` 이름의 TXT 레코드에 CA가 준 값을 넣어 증명한다 [L4]. 트래픽이 어디로 가는지와 상관이 없고, 인터넷에 열려 있지 않은 서버도 인증서를 받을 수 있다. 이 프로젝트에서 만드는 레코드는 다음 하나다.

```text
_acme-challenge.ticket.nyannyanpunch.cloud.  TXT  "<ACME가 준 검증 값>"
```

- 서비스용 A/ALIAS 레코드(`ticket.nyannyanpunch.cloud`, Route 53 장애 조치 레코드)는 건드리지 않는다. 이름이 다른 별도 레코드다.
- 발급 · 갱신 때마다 값이 바뀐다. 클라이언트가 넣고, 검증이 끝나면 지운다.
- 단점은 DNS를 바꿀 수 있는 자격 증명이 자동화 쪽에 있어야 한다는 것이다. Let's Encrypt 문서도 DNS API 자격 증명을 넓게 주지 말고 범위를 좁히라고 권한다 [L4].
- 참고: 한 번 넣어 두면 갱신 때 바꾸지 않아도 되는 새 방식(DNS-PERSIST-01)이 2026년에 나올 예정이라고 발표됐다 [L2]. 지금 쓸 수 있는지는 확인하지 못했다(확인 필요). 쓸 수 있다면 아래의 팀 간 권한 문제가 "AWS 팀이 TXT를 한 번 넣어 준다"로 끝난다.

### 팀이 다르다는 문제와 선택지

`nyannyanpunch.cloud` 영역은 AWS 팀의 Route 53에 있다. Azure 쪽 자동화가 TXT 레코드를 바꾸려면 셋 중 하나를 골라야 한다.

| | (a) 좁힌 IAM 역할 | (b) CNAME 위임 → Azure DNS | (c) 매번 수동 |
|---|---|---|---|
| AWS 팀이 할 일 | IAM 역할 1개 + OIDC 신뢰 설정(한 번) | CNAME 1개 + 하위 영역 NS 위임(한 번) | 갱신 때마다 TXT를 넣어 준다 |
| Azure 쪽이 갖는 AWS 권한 | TXT 레코드 하나를 바꾸는 권한 | 없음 | 없음 |
| 장기 비밀 키 | 없음(OIDC) | 없음(관리 ID) | 없음 |
| 갱신이 Route 53 제어 영역에 의존 | 한다 | 안 한다(이름 풀이만 필요) | 한다 |
| 자동화 | 가능 | 가능 | 불가능. 수명이 45일이 되면 한 달에 한 번 사람이 맞춰야 한다 |

#### (a) AWS 팀이 TXT 레코드 하나만 바꿀 수 있는 IAM 역할을 준다

Route 53은 `ChangeResourceRecordSets`에 레코드 이름 · 종류 · 동작 조건 키를 지원한다 [A1]. 조건 값은 소문자, 끝의 점 없이 적는다. 연산자는 `ForAllValues:StringEquals`다(요청 안의 모든 변경이 조건에 맞아야 허용).

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "AcmeChallengeTxtOnly",
      "Effect": "Allow",
      "Action": "route53:ChangeResourceRecordSets",
      "Resource": "arn:aws:route53:::hostedzone/<HOSTED_ZONE_ID>",
      "Condition": {
        "ForAllValues:StringEquals": {
          "route53:ChangeResourceRecordSetsNormalizedRecordNames": ["_acme-challenge.ticket.nyannyanpunch.cloud"],
          "route53:ChangeResourceRecordSetsRecordTypes": ["TXT"],
          "route53:ChangeResourceRecordSetsActions": ["CREATE", "UPSERT", "DELETE"]
        }
      }
    },
    {
      "Sid": "WaitForChange",
      "Effect": "Allow",
      "Action": "route53:GetChange",
      "Resource": "arn:aws:route53:::change/*"
    },
    {
      "Sid": "FindHostedZone",
      "Effect": "Allow",
      "Action": ["route53:ListHostedZonesByName", "route53:ListHostedZones"],
      "Resource": "*"
    }
  ]
}
```

- 이 역할이 탈취돼도 할 수 있는 일은 `_acme-challenge.ticket…` TXT를 바꾸는 것뿐이다. 서비스 레코드나 다른 이름은 못 바꾼다. 다만 그 TXT를 바꿀 수 있으면 이 도메인의 인증서를 발급받을 수 있으므로 가벼운 권한은 아니다(6절 CAA 참고).
- 도구마다 영역을 찾는 호출이 다르다. certbot의 Route 53 플러그인은 `ListHostedZones` · `GetChange` · `ChangeResourceRecordSets`를 쓴다 [C4]. cert-manager는 `GetChange` · `ChangeResourceRecordSets` · `ListResourceRecordSets` · `ListHostedZonesByName`을 안내하고, `hostedZoneID`를 지정하면 `ListHostedZonesByName`은 빼도 된다고 한다 [C1]. cert-manager를 쓸 때는 영역 리소스에 `route53:ListResourceRecordSets`를 더한다.
- cert-manager 문서의 예시 정책은 레코드 종류(TXT) 조건만 넣는다 [C1]. 이름 조건까지 넣은 위 정책으로 각 도구가 문제없이 동작하는지는 실행해 보지 않았다(확인 필요).

Azure 쪽이 이 역할을 맡는 방법(장기 액세스 키 없이)

| 자동화가 도는 곳 | 방법 | 상태 |
|---|---|---|
| GitHub Actions | AWS IAM에 GitHub OIDC 공급자(`https://token.actions.githubusercontent.com`, audience `sts.amazonaws.com`)를 등록하고, 역할의 신뢰 정책에서 `sub`를 `repo:cloud-beyond-space/ticket-infra:ref:refs/heads/main`으로 제한한다. 워크플로는 `aws-actions/configure-aws-credentials`로 역할을 맡는다 | GitHub 공식 문서에 있는 방식이다 [G2]. 이 프로젝트에서 실행해 보지는 않았다 |
| AKS 안의 cert-manager | cert-manager의 Route 53 solver가 Kubernetes ServiceAccount 토큰으로 STS `AssumeRoleWithWebIdentity`를 호출한다(`auth.kubernetes.serviceAccountRef`). 문서는 AWS 밖에 배포한 cert-manager에서도 된다고 적는다 [C1] | 기능 자체는 문서로 확인했다. **AKS의 OIDC 발급자 URL을 AWS IAM OIDC 공급자로 등록하는 절차 · audience 값 · 신뢰 정책의 `sub`(`system:serviceaccount:cert-manager:<SA 이름>`)는 문서에 예시가 없고(예시는 EKS) 실행해 보지 않았다. 설계만 있는 상태다(확인 필요)** |

- 저장소를 2026-07-15 이후에 만들었거나 불변 형식을 켰다면 `sub`가 `repo:<소유자>@<소유자 ID>/<저장소>@<저장소 ID>:ref:refs/heads/main` 형식이다 [G3]. `global/locals.tf`가 Entra 쪽에 두 형식을 모두 등록해 둔 것과 같은 이유다. AWS 신뢰 정책에도 실제 토큰의 `sub`를 확인하고 넣는다.
- 참고로 이 프로젝트의 이전 코드에는 Azure 함수 → AWS 방향의 "AWS IAM OIDC 공급자 + 역할" 방식(`integration_aws_federation`)이 있었다. 동기화를 빼면서 지웠으므로 그대로 가져다 쓸 구성은 없다.

#### (b) `_acme-challenge`를 Azure DNS 영역으로 CNAME 위임한다

Let's Encrypt는 검증할 때 CNAME을 따라간다. `_acme-challenge` 이름을 CNAME이나 NS로 다른 영역에 넘길 수 있다 [L4]. AWS 팀이 한 번만 레코드를 넣어 주면 그 뒤로 Azure 쪽은 자기 영역의 TXT만 바꾼다. AWS 자격 증명이 전혀 필요 없다.

```text
AWS Route 53 (nyannyanpunch.cloud) — AWS 팀이 한 번 넣는다
  acme.nyannyanpunch.cloud.                    NS     <Azure DNS 네임서버 4개>
  _acme-challenge.ticket.nyannyanpunch.cloud.  CNAME  _acme-challenge.ticket.acme.nyannyanpunch.cloud.

Azure DNS (acme.nyannyanpunch.cloud) — Azure 팀 소유. 자동화가 갱신 때마다 바꾼다
  _acme-challenge.ticket.acme.nyannyanpunch.cloud.  TXT  "<검증 값>"
```

- 하위 영역 이름(`acme.nyannyanpunch.cloud`)은 예시다. Azure DNS 영역은 `bootstrap-state`에 두는 것이 맞다(인증서 볼트와 같은 이유: 환경을 지워도 남아야 한다).
- cert-manager는 solver에 `cnameStrategy: Follow`를 주면 CNAME을 따라가 실제로 바꿀 영역을 찾는다 [C3]. Azure DNS solver는 워크로드 ID를 지원하고, 관리 ID에 그 영역의 `DNS Zone Contributor` 역할을 준다 [C2].
- certbot의 Route 53 플러그인은 이 방식에 쓸 수 없다(바꿀 영역이 Route 53이 아니다). Azure DNS를 지원하는 클라이언트가 필요하다. lego에는 `azuredns` 공급자가 있고 OIDC · 워크로드 ID 인증을 지원한다 [C5]. lego가 CNAME을 따라가 위임된 영역에 TXT를 쓰는지는 이 문서를 쓰면서 확인하지 못했다(확인 필요). acme.sh의 `--challenge-alias`도 같은 목적의 기능으로 알려져 있으나 확인하지 않았다(확인 필요).
- 장점은 갱신이 Route 53 **제어 영역**(레코드 변경 API)에 의존하지 않는다는 것이다. CNAME을 풀어 주는 Route 53 이름 풀이만 살아 있으면 된다. 재해 복구 사이트의 인증서 갱신이 주 사이트 클라우드의 API에 매이지 않는다.
- 단점은 Azure DNS 영역 하나가 더 생기고(월 요금 소액, 확인 필요) 구조를 설명하기가 (a)보다 어렵다는 것이다.

#### (c) 매번 사람이 TXT를 넣는다

Azure 쪽에서 `certbot --manual`로 검증 값을 받아 AWS 팀에 전달하고, AWS 팀이 TXT를 넣은 뒤 계속 진행하는 방식이다. 처음 한 번 시험해 보는 용도로는 쓸 수 있다. 운영에는 쓸 수 없다. 지금도 90일에 한 번, 2028년부터는 45일 수명이라 한 달에 한 번 두 팀이 시간을 맞춰야 하고, 한 번 놓치면 전환 시점에 만료된 인증서가 나간다. Let's Encrypt도 수동 갱신을 권하지 않는다 [L2].

## 4. 저장 · 자동화 설계 두 가지

| | A. cert-manager → Kubernetes Secret | B. 예약 작업 → Key Vault |
|---|---|---|
| 인증서가 있는 곳 | AKS 안의 Secret(`ticketing` 네임스페이스) | `bootstrap-state`의 Key Vault `kv-otu-ticket-cert` |
| 갱신 주체 | 클러스터 안에서 항상 도는 cert-manager | 매일 한 번 도는 예약 작업 |
| App Gateway에 올리는 주체 | AGIC(Ingress `spec.tls`를 보고 업로드) | App Gateway가 Key Vault에서 직접 읽는다 |
| `core` Terraform 변경 | 필요(`ssl_certificate`를 `ignore_changes`에 추가, `infra_appgw_tls` 비움) | 없음(`infra_appgw_tls`의 비밀 ID 값만 바꾼다) |
| 클러스터를 지웠다 만들면 | 인증서가 사라진다. 다시 발급받는다 | 인증서는 그대로 있다 |
| 개인 키가 지나가는 곳 | 클러스터 안에서만 | 실행 환경(러너) → Key Vault |

### 설계 A. cert-manager → Secret → Ingress `spec.tls` → AGIC

```text
cert-manager (AKS, system 노드)
   │ ① Certificate 리소스를 보고 ACME 주문
   │ ② DNS-01: Route 53 또는 Azure DNS에 TXT _acme-challenge… 생성
   │ ③ Let's Encrypt가 TXT를 조회해 검증 → 인증서 발급 → TXT 삭제
   ▼
Secret ticket-tls (kubernetes.io/tls, 네임스페이스 ticketing)
   │ ④ Ingress spec.tls.secretName 이 이 Secret을 가리킨다
   ▼
AGIC ──⑤ 인증서를 Application Gateway에 올리고 443 리스너를 만든다──▶ Application Gateway
   ▲
   └─ ⑥ 수명의 2/3 시점에 cert-manager가 Secret을 갱신 → AGIC가 다시 올린다
```

순서

1. cert-manager를 설치한다(Argo CD Application 또는 `bootstrap-argocd`). 컨트롤러는 system 노드 풀에 둔다.
2. DNS 권한을 준비한다. (a)면 AWS IAM 역할 + AKS OIDC 발급자 신뢰, (b)면 Azure DNS 영역 + 관리 ID + 페더레이션 자격 증명(`system:serviceaccount:cert-manager:cert-manager`) [C2].
3. `ClusterIssuer`를 스테이징 주소로 먼저 만들어 발급이 되는지 본 뒤 운영 주소로 바꾼다.
4. `Certificate`를 만든다. Secret이 생긴다.
5. Ingress에 `host`와 `spec.tls`를 넣는다. AGIC가 인증서를 게이트웨이에 올린다 [M4].

예시: ClusterIssuer((a) Route 53, ServiceAccount 토큰으로 역할을 맡는 방식 [C1])

```yaml
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: letsencrypt-prod
spec:
  acme:
    # 시험할 때는 https://acme-staging-v02.api.letsencrypt.org/directory
    server: https://acme-v02.api.letsencrypt.org/directory
    email: <운영 담당 메일>
    privateKeySecretRef:
      name: letsencrypt-prod-account-key   # ACME 계정 키가 들어가는 Secret
    solvers:
    - selector:
        dnsZones:
        - nyannyanpunch.cloud
      dns01:
        route53:
          region: ap-northeast-2
          hostedZoneID: <HOSTED_ZONE_ID>
          role: arn:aws:iam::<AWS_ACCOUNT_ID>:role/<acme-dns01 역할 이름>
          auth:
            kubernetes:
              serviceAccountRef:
                name: cert-manager-route53   # cert-manager 네임스페이스의 전용 ServiceAccount
---
# cert-manager가 위 ServiceAccount의 토큰을 발급받을 수 있게 한다
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: cert-manager-route53-tokenrequest
  namespace: cert-manager
rules:
- apiGroups: [""]
  resources: ["serviceaccounts/token"]
  resourceNames: ["cert-manager-route53"]
  verbs: ["create"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: cert-manager-route53-tokenrequest
  namespace: cert-manager
subjects:
- kind: ServiceAccount
  name: cert-manager
  namespace: cert-manager
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: cert-manager-route53-tokenrequest
```

예시: solver만 (b) Azure DNS로 바꾼 경우 [C2] [C3]

```yaml
    solvers:
    - selector:
        dnsZones:
        - nyannyanpunch.cloud
      dns01:
        cnameStrategy: Follow          # _acme-challenge 의 CNAME을 따라가 실제 영역을 찾는다
        azureDNS:
          hostedZoneName: acme.nyannyanpunch.cloud
          resourceGroupName: tfstate   # bootstrap-state 리소스 그룹에 영역을 둔 경우
          subscriptionID: <SUBSCRIPTION_ID>
          environment: AzurePublicCloud
          managedIdentity:
            clientID: <관리 ID의 client ID>
```

이 경우 cert-manager Pod에 `azure.workload.identity/use: "true"` 레이블이 붙어야 한다(Helm `podLabels`) [C2].

예시: Certificate와 Ingress

```yaml
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: ticket-tls
  namespace: ticketing
spec:
  secretName: ticket-tls
  dnsNames:
  - ticket.nyannyanpunch.cloud
  issuerRef:
    name: letsencrypt-prod
    kind: ClusterIssuer
  privateKey:
    algorithm: RSA
    size: 2048
---
# apps/ticket/k8s/overlays/aks/ingress.yaml 에서 바뀌는 부분만
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: ticketing
  namespace: ticketing
  annotations:
    appgw.ingress.kubernetes.io/health-probe-path: /healthz
    appgw.ingress.kubernetes.io/ssl-redirect: "true"
    # appgw-ssl-certificate 주석은 쓰지 않는다. spec.tls 가 있으면 무시된다
spec:
  ingressClassName: azure-application-gateway
  tls:
  - hosts:
    - ticket.nyannyanpunch.cloud
    secretName: ticket-tls
  rules:
  - host: ticket.nyannyanpunch.cloud
    http:
      paths: []   # 기존 경로(/api → backend, / → frontend) 그대로
```

- cert-manager는 기본으로 수명의 2/3 시점에 갱신한다 [C6]. Let's Encrypt의 권고와 같다.
- cert-manager 1.18부터 개인 키 회전 기본값이 `Always`다(갱신 때마다 새 키) [C6].

**지금 코드와 충돌하는 부분(중요).** `core/modules/edge/main-tls.tf` 머리말이 적어 둔 대로, 지금 구성은 Terraform이 `ssl_certificate`를 관리한다(`main-appgw.tf`의 `ignore_changes`에서 일부러 뺐다). 이 상태에서 Ingress에 `spec.tls`를 쓰면 다음 일이 생긴다.

1. AGIC가 Secret의 인증서를 게이트웨이에 올리고 443 리스너가 그 인증서를 참조한다.
2. 다음 `terraform apply`에서 Terraform은 자기 설정에 없는 인증서를 지우려 한다.
3. 리스너가 참조 중이라 변경이 실패한다. `core` apply가 계속 막힌다.

또 `spec.tls`가 있으면 `appgw-ssl-certificate` 주석은 무시된다 [M2]. 두 방식을 한 Ingress에서 같이 쓸 수 없다.

설계 A를 고르면 Terraform에서 바꿔야 하는 것

| 파일 | 바꿀 내용 |
|---|---|
| `core/modules/edge/main-appgw.tf` | `lifecycle.ignore_changes` 목록에 `ssl_certificate`를 넣는다. 인증서를 AGIC가 관리하게 넘긴다 |
| `core/env.{env}.tfvars` | `infra_appgw_tls`를 비운다(주석 처리한 지금 상태 그대로). `ssl_certificate` 블록과 Key Vault 역할 할당(`appgw_key_vault`)이 만들어지지 않는다 |
| `core/modules/edge/main-tls.tf` | 머리말의 "ssl_certificate를 ignore_changes에서 뺀 이유"를 설계 A 기준으로 고쳐 쓴다 |
| `README.md` "알아둘 것" | "`spec.tls`는 쓰지 않는다" 항목을 반대로 고친다 |
| 앱 저장소 `k8s/overlays/aks/ingress.yaml` | 위 예시처럼 `host` · `spec.tls` 추가 |

```hcl
  lifecycle {
    ignore_changes = [
      backend_address_pool,
      backend_http_settings,
      frontend_port,
      http_listener,
      probe,
      redirect_configuration,
      request_routing_rule,
      rewrite_rule_set,
      ssl_certificate, # 설계 A: AGIC가 Secret에서 올린 인증서를 Terraform이 지우지 않게 한다
      url_path_map,
      tags,
    ]
  }
```

`ignore_changes`에 넣으면 나중에 `infra_appgw_tls`를 채워도 반영되지 않는다(머리말에 적힌 대로 생성 때만 적용된다). 설계 A에서 B(또는 App Service Certificate)로 돌아갈 때는 이 줄을 다시 빼야 한다.

**대기(warm standby) 상태에서의 문제**

- cert-manager는 대기 중에도 계속 돌아야 한다. `aks-standby` overlay는 backend만 0개로 줄이고 Ingress는 남기므로 Secret과 리스너는 유지된다. cert-manager가 멈춰 있으면 대기 기간에 인증서가 만료되고, 전환한 순간 만료된 인증서가 나간다. system 노드 풀을 줄일 때 cert-manager Pod가 뜰 자리를 남겨야 한다.
- 인증서가 클러스터 안에만 있다. `core`를 지웠다 다시 만들면 Secret이 사라지고 cert-manager가 처음부터 다시 발급받는다. 일주일에 같은 이름으로 5장까지만 발급되므로 [L1] 환경을 자주 지웠다 만드는 지금 작업 방식에서는 한도에 걸릴 수 있다. 전환 직전에 클러스터를 새로 만든 경우에는 발급이 끝날 때까지(DNS 전파 포함 몇 분, 실패하면 더) HTTPS가 열리지 않는다.
- 전환 시점이 AWS 장애 중이고 DNS 방식이 (a)면 Route 53 변경 API가 안 될 수 있다. 그러면 새 발급이 불가능하다.

장단점

| 장점 | 단점 |
|---|---|
| 쿠버네티스에서 가장 널리 쓰는 방식. 갱신 · 재시도 · 상태 표시(`kubectl describe certificate`)가 내장돼 있다 | `core` Terraform과 문서를 바꿔야 한다 |
| 개인 키가 클러스터 밖으로 나가지 않는다 | 인증서가 클러스터 수명에 묶인다. 지금 만든 "인증서는 `bootstrap-state` 볼트에 두고 지우지 않는다"는 결정과 맞지 않는다 |
| 도메인 · 인증서가 늘어나면 리소스만 추가하면 된다 | 대기 중에도 cert-manager가 돌아야 한다 |
| | (a)를 쓰면 AKS → AWS 페더레이션이 확인되지 않은 설계다 |

### 설계 B. 예약 작업 → DNS-01 → PFX → Key Vault → Application Gateway

```text
GitHub Actions (schedule, 매일 한 번)
   │ ① OIDC → Entra ID(github-actions 앱) 로그인
   │ ② Key Vault 인증서 ticket-tls 의 만료일 조회 → 남은 기간이 수명의 1/3 이상이면 여기서 끝
   │ ③ OIDC → AWS STS: TXT 레코드 하나만 바꿀 수 있는 역할을 맡는다
   │ ④ certbot: ACME 주문 → Route 53에 TXT _acme-challenge.ticket… 생성
   │            → Let's Encrypt 검증 → 인증서 발급 → TXT 삭제
   │ ⑤ openssl: fullchain.pem + privkey.pem → PFX
   │ ⑥ az keyvault certificate import → 같은 이름의 새 버전
   ▼
Key Vault kv-otu-ticket-cert (bootstrap-state, 삭제 잠금)
   │ ⑦ Application Gateway가 관리 ID(Key Vault Secrets User)로 버전 없는 비밀 ID를 4시간마다 다시 읽는다
   ▼
Application Gateway ssl_certificate "appgw-tls" ──▶ 443 리스너(AGIC가 Ingress 주석 appgw-ssl-certificate 로 생성)
```

왜 지금 코드를 그대로 쓸 수 있는가

- Application Gateway는 Key Vault의 인증서를 **비밀 식별자**로 참조한다. 버전을 뺀 식별자를 주면 인스턴스가 4시간 간격으로 Key Vault를 조회해 새 버전이 있으면 리스너의 인증서를 자동으로 바꾼다 [M1]. `edge/variables.tf`의 `appgw_tls` 검증이 버전 없는 ID만 받는 것이 이 때문이다.
- `az keyvault certificate import`는 인증서와 개인 키가 든 PKCS12(PFX) 또는 PEM 파일을 받는다 [M7]. Key Vault에 인증서를 가져오면 같은 이름의 비밀이 함께 생긴다. 주소는 `https://kv-otu-ticket-cert.vault.azure.net/secrets/<인증서 이름>`이다. 이 값을 `infra_appgw_tls.key_vault_secret_id`에 넣는다.
- 게이트웨이 쪽 인증서 이름(`appgw-tls`)과 Ingress 주석은 그대로다. 누가 발급한 인증서인지는 게이트웨이도 AGIC도 모른다.
- Application Gateway는 PFX 형식만 받고, Key Vault 인증서는 개인 키를 내보낼 수 있어야 한다 [M1]. 그래서 PEM을 PFX로 바꿔서 넣는다.
- 게이트웨이 설정을 아무거나 바꾸면 그 즉시 Key Vault를 다시 확인한다 [M1]. 4시간을 기다리기 싫을 때 쓸 수 있다.

예약 작업을 돌릴 수 있는 곳

| 곳 | Azure 인증 | AWS 인증((a)일 때) | 평가 |
|---|---|---|---|
| **GitHub Actions `schedule`** | 이미 있는 OIDC 앱(`global`) | GitHub OIDC → IAM 역할 [G2] | 가장 단순하다. 새 인프라가 없고 두 클라우드 모두 장기 키가 없다. 클러스터 상태와 무관하다 |
| AKS CronJob | 워크로드 ID | AKS OIDC → IAM 역할(확인 필요) 또는 (b) | 클러스터가 있어야 돈다. 대기 중 노드를 줄이거나 환경을 지우면 갱신이 멈춘다 |
| Azure Functions 타이머 | 관리 ID | Entra 앱 → IAM 역할(지운 `integration_aws_federation`과 같은 방식. 새로 만들어야 한다) | 가능하지만 ACME 클라이언트를 함수 코드로 넣어야 한다. 지금 함수 앱은 Java 21이라 certbot을 그대로 쓸 수 없다 |

GitHub Actions의 `schedule`은 기본 브랜치의 최신 커밋에서만 돌고, 부하가 큰 시간(매시 정각 등)에는 늦어질 수 있다. 공개 저장소는 60일 동안 활동이 없으면 예약 워크플로가 자동으로 꺼진다 [G1]. 그래서 시각을 정각에서 비켜 잡고, 워크플로가 꺼진 경우를 6절의 별도 만료 감시로 잡는다.

#### 준비물

| 누가 | 무엇 | 비고 |
|---|---|---|
| AWS 팀 | 3절 (a)의 IAM 정책을 붙인 역할, GitHub OIDC 공급자, 신뢰 정책(`aud` = `sts.amazonaws.com`, `sub` = ticket-infra 저장소의 main) | 역할 ARN을 저장소 변수 `AWS_ACME_ROLE_ARN`에 넣는다(비밀이 아니다) |
| Azure | CI 서비스 주체(`global`의 github-actions 앱)에 `kv-otu-ticket-cert` 범위로 **Key Vault Certificates Officer** 역할 | 구독 Owner는 Key Vault 데이터 영역 권한이 아니다. RBAC 모델 볼트는 데이터 역할을 따로 줘야 한다 [M6]. `bootstrap-state/main-keyvault.tf`에 역할 할당을 하나 더하는 코드 변경이 필요하다(이 문서에서는 고치지 않았다) |
| Azure | `infra_appgw_tls.key_vault_secret_id`를 새 비밀 주소로 | 한 번만. 5절 |
| 공통 | CAA 레코드 확인 | 6절 |

Key Vault Certificates Officer는 "권한 관리를 뺀 인증서에 대한 모든 작업"이다 [M6]. 가져오기와 만료일 조회가 여기에 들어간다. `kv-otu-ticket-cert`는 공용 네트워크 접근이 열려 있고 RBAC으로만 통제하므로(`bootstrap-state/main-keyvault.tf`) GitHub 러너에서 바로 닿는다.

#### 예시 워크플로

`ci/ticket-infra/.github/workflows/infra.tls.renew.yml`로 두는 것을 가정한 예시다. 실행해 보지 않았다.

```yaml
name: infra.tls.renew

on:
  schedule:
    - cron: "17 18 * * *" # 매일 03:17 KST(UTC 18:17). 정각을 피한다
  workflow_dispatch:
    inputs:
      force:
        description: 남은 기간과 상관없이 새로 발급한다
        type: boolean
        default: false
      staging:
        description: Let's Encrypt 스테이징에서 발급해 시험용 이름으로 넣는다
        type: boolean
        default: false

permissions:
  id-token: write # Azure · AWS OIDC 토큰 발급
  contents: read

# 발급이 겹치지 않게 한다(중복 인증서 한도: 7일에 5장)
concurrency:
  group: infra-tls-renew
  cancel-in-progress: false

env:
  DOMAIN: ticket.nyannyanpunch.cloud
  KEY_VAULT: kv-otu-ticket-cert
  # 스테이징 인증서는 게이트웨이가 읽는 이름과 섞이지 않게 다른 이름에 넣는다
  CERT_NAME: ${{ inputs.staging && 'ticket-tls-staging' || 'ticket-tls' }}
  AWS_REGION: ap-northeast-2

jobs:
  renew:
    runs-on: ubuntu-24.04
    timeout-minutes: 20
    steps:
      - name: Azure Login (OIDC)
        uses: azure/login@7184910d9eb2b1c5e48f7073824a90609bb9b6d6 # v2
        with:
          client-id: ${{ secrets.AZURE_CLIENT_ID }}
          tenant-id: ${{ secrets.AZURE_TENANT_ID }}
          subscription-id: ${{ secrets.AZURE_SUBSCRIPTION_ID }}

      # 남은 기간이 전체 수명의 1/3보다 짧으면 갱신한다(90일 → 30일, 64일 → 21일, 45일 → 15일)
      # 볼트를 못 읽으면 여기서 실패한다. 발급까지 가지 않으므로 한도를 쓰지 않는다
      - name: Check expiry
        id: check
        env:
          FORCE: ${{ inputs.force }}
        run: |
          set -euo pipefail
          count=$(az keyvault certificate list --vault-name "$KEY_VAULT" \
            --query "length([?name=='$CERT_NAME'])" -o tsv)
          if [ "$count" = "0" ] || [ "$FORCE" = "true" ]; then
            echo "renew=true" >> "$GITHUB_OUTPUT"
            exit 0
          fi
          read -r not_before expires < <(az keyvault certificate show \
            --vault-name "$KEY_VAULT" --name "$CERT_NAME" \
            --query "[attributes.notBefore, attributes.expires]" -o tsv | tr '\n' ' ')
          now=$(date -u +%s)
          nbf=$(date -u -d "$not_before" +%s)
          exp=$(date -u -d "$expires" +%s)
          echo "남은 기간: $(( (exp - now) / 86400 ))일 / 전체 $(( (exp - nbf) / 86400 ))일" >> "$GITHUB_STEP_SUMMARY"
          if [ $(( (exp - now) * 3 )) -lt $(( exp - nbf )) ]; then
            echo "renew=true" >> "$GITHUB_OUTPUT"
          else
            echo "renew=false" >> "$GITHUB_OUTPUT"
          fi

      # TXT 레코드 하나만 바꿀 수 있는 역할. 저장소 규칙대로 커밋 SHA로 고정해서 쓴다
      - name: AWS Login (OIDC)
        if: steps.check.outputs.renew == 'true'
        uses: aws-actions/configure-aws-credentials@v4
        with:
          role-to-assume: ${{ vars.AWS_ACME_ROLE_ARN }}
          aws-region: ${{ env.AWS_REGION }}

      - name: Issue certificate (DNS-01, Route 53)
        if: steps.check.outputs.renew == 'true'
        env:
          ACME_EMAIL: ${{ vars.ACME_EMAIL }}
          STAGING: ${{ inputs.staging }}
        run: |
          set -euo pipefail
          umask 077
          work="$RUNNER_TEMP/acme"
          python3 -m venv "$work/venv"
          "$work/venv/bin/pip" install --quiet certbot certbot-dns-route53
          extra=()
          if [ "$STAGING" = "true" ]; then extra+=(--test-cert); fi
          # --agree-tos: Let's Encrypt 가입자 약관에 동의한다는 뜻이다. 넣기 전에 약관을 확인한다
          "$work/venv/bin/certbot" certonly \
            --non-interactive --agree-tos --email "$ACME_EMAIL" \
            --dns-route53 -d "$DOMAIN" \
            --key-type rsa --rsa-key-size 2048 \
            --config-dir "$work/config" --work-dir "$work/work" --logs-dir "$work/logs" \
            "${extra[@]}"

      - name: Import into Key Vault
        if: steps.check.outputs.renew == 'true'
        run: |
          set -euo pipefail
          umask 077
          live="$RUNNER_TEMP/acme/config/live/$DOMAIN"
          pfx="$RUNNER_TEMP/acme/cert.pfx"
          # 서버 인증서 + 중간 인증서 + 개인 키를 PFX 하나로 묶는다. 암호는 빈 문자열
          openssl pkcs12 -export \
            -inkey "$live/privkey.pem" -in "$live/fullchain.pem" \
            -out "$pfx" -passout pass:
          az keyvault certificate import \
            --vault-name "$KEY_VAULT" --name "$CERT_NAME" --file "$pfx" \
            --query "{id:id, expires:attributes.expires}" -o table >> "$GITHUB_STEP_SUMMARY"

      # 러너는 한 번 쓰고 버려지지만 개인 키를 남기지 않는다. 산출물(artifact)로 올리지 않는다
      - name: Clean up
        if: always()
        run: rm -rf "$RUNNER_TEMP/acme"
```

워크플로 설명

- **만료일 확인을 먼저 한다.** 갱신할 필요가 없는 날은 Azure에만 로그인하고 끝난다. AWS 역할을 맡지도 Let's Encrypt를 부르지도 않는다.
- **매일 돌린다.** "주 1회 실행, 30일 미만이면 갱신"도 90일 인증서에서는 충분하다. 다만 수명이 45일이 되면 갱신 기준이 15일로 줄어 주 1회로는 재시도 기회가 두 번뿐이다. 확인만 하는 실행은 몇 초라서 매일로 잡았다. 갱신이 실패해도 다음 날 다시 시도한다.
- **RSA 2048로 고정했다.** certbot의 기본 키 종류는 ECDSA로 알고 있다. Application Gateway v2가 ECDSA 인증서를 리스너에 받는지는 공식 문서에서 확인하지 못했다(확인 필요). App Service Certificate와 같은 RSA로 맞추는 쪽이 안전하다.
- **상태를 남기지 않는다.** 러너에는 이전 실행의 certbot 디렉터리가 없으므로 발급할 때마다 ACME 계정이 새로 만들어진다. 발급이 두 달에 한 번이라 계정 한도(IP당 3시간에 10개 [L1])에는 걸리지 않는다. 계정을 고정하려면(6절의 CAA `accounturi`를 쓰려면 필요) 계정 키를 Key Vault 비밀로 보관했다가 실행 때 내려받아야 하고, 그러면 CI 주체에 비밀 읽기 권한이 더 필요하다.
- **빈 암호 PFX.** App Service Certificate가 Key Vault에 넣는 PFX도 암호가 빈 문자열이다 [M5]. OpenSSL 3이 기본 알고리즘으로 만든 PFX를 Key Vault가 문제없이 받는지는 실행해 보지 않았다(확인 필요). 가져오기가 형식 오류로 실패하면 이 부분부터 본다.
- **스테이징 입력.** `staging`을 켜면 한도가 큰 스테이징 CA에서 발급해 `ticket-tls-staging`에 넣는다. 게이트웨이가 읽는 `ticket-tls`는 건드리지 않는다. 권한 · DNS · 변환 · 가져오기 전체를 운영 한도를 쓰지 않고 시험할 수 있다.

#### 실패 알림

- 워크플로가 실패하면 GitHub가 알림을 보낸다. 예약 워크플로의 알림이 누구에게 가는지는 GitHub 설정에 따른다(확인 필요). 팀 채널로 받으려면 `if: failure()` 단계에서 웹훅을 부른다.
- 갱신 기준(수명의 1/3)에 들어선 뒤 실패가 이어지면 매일 알림이 온다. 90일 인증서 기준으로 만료까지 30번의 재시도 기회가 있다.
- 워크플로 자체가 돌지 않는 경우(예약 비활성화, 파일 삭제, GitHub 장애)는 실패 알림이 오지 않는다. 6절의 독립된 만료 감시가 필요한 이유다.

장단점

| 장점 | 단점 |
|---|---|
| `core` Terraform을 바꾸지 않는다. App Service Certificate와 같은 경로(Key Vault → App Gateway)를 쓴다 | 발급 → 변환 → 가져오기를 직접 엮은 스크립트다. cert-manager 같은 내장 재시도 · 상태 표시가 없다 |
| 인증서가 `bootstrap-state` 볼트에 있어 `core`를 지웠다 만들어도 남는다. 다시 만든 게이트웨이가 바로 읽는다 | 개인 키가 러너를 한 번 거친다 |
| 클러스터와 무관하다. 대기 중 노드 수 · cert-manager 상태를 신경 쓰지 않는다 | GitHub Actions에 의존한다(예약 지연 · 비활성화) |
| Azure · AWS 모두 GitHub OIDC로 붙는다. 장기 키가 없고 문서로 확인된 방식이다 | 새 버전이 게이트웨이에 반영되기까지 최대 4시간 |
| 되돌리기가 쉽다. 비밀 ID 한 줄만 바꾸면 된다 | CI 주체에 인증서 볼트 쓰기 권한이 생긴다 |

### 권고

**설계 B(GitHub Actions 예약 작업 → Key Vault)에 DNS 방식 (a)(좁힌 IAM 역할 + GitHub OIDC)를 권한다.**

1. 지금 코드와 결정을 그대로 살린다. 인증서 전용 볼트를 `bootstrap-state`에 두고 지우지 않기로 한 이유(환경을 지워도 인증서는 남는다)가 Let's Encrypt에서도 똑같이 유효하다. 설계 A는 인증서를 다시 클러스터 수명에 묶는다.
2. 대기 사이트의 요구와 맞는다. 전환 순간에 필요한 것은 "유효한 인증서가 이미 게이트웨이에 올라가 있는 것"이다. B는 클러스터가 작거나 없어도 볼트의 인증서가 계속 갱신된다.
3. 바꾸는 범위가 가장 작다. 워크플로 파일 하나, 역할 할당 하나, tfvars 한 줄이다. 되돌릴 때도 tfvars 한 줄이다.
4. 인증 경로가 모두 문서로 확인된 방식이다. 설계 A + (a)의 AKS → AWS 페더레이션은 설계만 있다.

DNS 방식은 (a)로 시작한다. AWS 팀이 Azure 쪽에 IAM 역할을 내주기 어렵다고 하거나, 갱신이 AWS API에 의존하는 것 자체를 없애고 싶으면 (b)로 바꾼다. 그때는 워크플로의 발급 단계만 Azure DNS를 지원하는 클라이언트로 바꾸면 되고 나머지(변환 · 가져오기 · 게이트웨이)는 같다.

쿠버네티스 안에서 인증서를 여러 장 다루게 되거나(서비스 · 도메인이 늘어남) 게이트웨이를 Application Gateway for Containers 같은 Gateway API 방식으로 바꾸게 되면 그때 설계 A를 다시 본다.

## 5. App Service Certificate에서 옮기는 순서와 되돌리기

설계 B 기준이다. 두 인증서는 같은 볼트에 다른 이름의 비밀로 같이 있을 수 있다. 그래서 끊김 없이 바꾸고 되돌릴 수 있다.

옮기기

1. CAA 레코드를 확인한다(6절). `letsencrypt.org`가 막혀 있으면 AWS 팀에 추가를 요청한다.
2. AWS 팀에 IAM 역할을 요청하고 ARN을 받는다. Azure 쪽은 CI 주체에 Key Vault Certificates Officer 역할을 준다.
3. 워크플로를 `staging: true`로 수동 실행한다. `ticket-tls-staging`이 볼트에 생기는지, Route 53에 TXT가 남지 않았는지 본다.
4. `force: true`로 운영 발급을 한 번 한다. `ticket-tls`가 생긴다. 이때까지 게이트웨이는 여전히 App Service Certificate를 쓴다.
5. `env.{env}.tfvars`의 `infra_appgw_tls.key_vault_secret_id`를 `https://kv-otu-ticket-cert.vault.azure.net/secrets/ticket-tls`로 바꾸고 `core`를 apply한다. `key_vault_id`와 게이트웨이 인증서 이름(`appgw-tls`), Ingress 주석은 그대로다.
6. 게이트웨이가 내주는 인증서를 확인한다. 대기 중에는 도메인이 AWS를 가리키므로 게이트웨이 IP에 직접 붙는다.
   ```bash
   openssl s_client -connect <APPGW_PUBLIC_IP>:443 -servername ticket.nyannyanpunch.cloud </dev/null 2>/dev/null \
     | openssl x509 -noout -issuer -dates
   ```
   발급자가 Let's Encrypt이고 만료일이 약 90일 뒤면 된다.
7. 예약 실행이 며칠 정상으로 도는지 본다(매일 "남은 기간" 요약이 찍힌다).
8. App Service Certificate의 자동 갱신을 끈다. 주문 리소스를 지우면 인증서가 **폐기(revoke)**되므로 [M5] 되돌릴 일이 없다고 확신한 뒤에 지운다. 지우면 Azure가 볼트에 건 `AppServiceCertificateLock`도 정리 대상이다(확인 필요). `bootstrap-state`이 만든 `do-not-delete` 잠금은 그대로 둔다.

되돌리기

- `infra_appgw_tls.key_vault_secret_id`를 App Service Certificate의 비밀 주소로 되돌리고 `core`를 apply한다. App Service Certificate가 아직 유효하고 지우지 않았을 때만 가능하다.
- 이미 지웠다면 새로 구매 → 도메인 검증 → 볼트 저장을 다시 해야 한다. 그 사이에는 Let's Encrypt 인증서의 남은 기간으로 버틴다.
- 남은 결제 기간에 대한 환불 조건은 확인하지 않았다(확인 필요).

설계 A로 옮기는 경우에는 순서가 다르다. 4절의 Terraform 변경(`ignore_changes`에 `ssl_certificate` 추가)을 먼저 apply하고, 그다음 Ingress에 `spec.tls`를 넣는다. 순서를 바꾸면 `core` apply가 막힌다.

## 6. 위험과 운영

| 항목 | 내용 | 대응 |
|---|---|---|
| 만료 감시 | 갱신 자동화와 **별개의** 감시가 있어야 한다. 자동화가 조용히 멈춘 경우를 자동화 자신은 알리지 못한다 | Application Gateway는 Key Vault를 못 읽으면 Advisor · Resource Health에 표시한다 [M1]. 이것은 "못 읽음"만 잡고 "곧 만료"는 잡지 않는다. Key Vault의 인증서 만료 임박 이벤트(Event Grid) 또는 외부에서 인증서 만료일을 보는 점검을 따로 건다(구성 방법 확인 필요) |
| 발급 한도 | 같은 이름으로 7일에 5장 [L1] | 시험은 스테이징에서. 운영 발급은 `concurrency`로 겹치지 않게. 설계 A에서는 클러스터 재생성 횟수를 의식한다 |
| 검증 실패 반복 | 이름당 1시간에 5회 실패 [L1] | IAM · DNS 설정을 바꾼 뒤에는 스테이징으로 먼저 확인한다 |
| 개인 키 | 설계 B에서는 러너에서 만들어져 Key Vault로 간다. 로그 · 산출물에 남기지 않는다. 볼트에서는 RBAC(게이트웨이 ID는 Secrets User, CI는 Certificates Officer)으로만 접근한다 | `umask 077`, 작업 디렉터리 삭제, artifact 업로드 금지. 유출이 의심되면 `force`로 새 키를 발급하고 이전 인증서를 폐기한다 |
| CI 주체의 권한 | github-actions 앱은 구독 Owner다. 인증서 볼트 쓰기 권한이 더해진다 | 갱신 전용 Entra 앱(페더레이션 subject 하나, 볼트 범위 역할 하나)을 따로 만드는 것이 최소 권한에 맞다. 지금 구조에서는 선택 사항이다 |
| AWS 장애 중 갱신 | DNS 방식 (a)는 Route 53 **변경 API**가 살아 있어야 한다. Route 53의 이름 풀이(데이터 영역)와 변경 API(제어 영역)는 별개이고, AWS 장애 때 변경 API가 먼저 영향을 받을 수 있다(구체적 동작은 확인 필요) | 이미 올라간 인증서는 장애와 무관하게 유효하다. 갱신 기준이 수명의 1/3이므로 90일 인증서면 30일, 45일 인증서면 15일의 여유가 있다. 그보다 긴 장애가 걱정이면 (b)로 간다. (b)도 CNAME을 풀어 줄 Route 53 이름 풀이는 필요하다 |
| 전환 뒤 장기 운영 | AWS가 오래 돌아오지 않으면 DNS 영역 자체를 옮겨야 하는 상황이다. 인증서 갱신만의 문제가 아니다 | DR 절차서에 "DNS 영역 이전" 항목이 있는지 확인한다 |
| CAA 레코드 | CA는 발급 전에 CAA를 확인한다. 가장 구체적인 이름부터 등록 도메인까지 올라가며 처음 만난 CAA를 따른다. CAA가 아예 없으면 모든 공인 CA가 발급할 수 있다 [L5] | `nyannyanpunch.cloud`에 CAA가 있는지 AWS 팀에 확인한다(`dig CAA nyannyanpunch.cloud`). ACM용 값(`amazon.com` 등)이나 App Service Certificate용 `godaddy.com` [M5] 만 있으면 Let's Encrypt 발급이 거부된다. `0 issue "letsencrypt.org"`를 추가한다. AWS 쪽 ACM 인증서도 같은 CAA를 보므로 기존 값을 지우면 안 된다 |
| CAA로 발급 주체 좁히기 | `accounturi`로 특정 ACME 계정만, `validationmethods`로 `dns-01`만 허용할 수 있다 [L5] | ACME 계정을 고정해야 쓸 수 있다(설계 B의 기본 예시는 계정이 매번 바뀐다). 보안 요구가 높으면 계정 키를 보관하는 방식으로 바꾼 뒤 적용한다 |
| 수명 단축 일정 | 2027-02-10 64일, 2028-02-16 45일 [L2] | 예시의 갱신 기준은 비율(1/3)이라 그대로 동작한다. 스테이징에는 약 한 달 먼저 적용되므로 [L2] 그때 스테이징 실행으로 확인한다 |
| 반영 지연 | 볼트에 새 버전이 들어가도 게이트웨이는 최대 4시간 뒤에 읽는다 [M1] | 갱신 기준이 넉넉해 문제가 되지 않는다. 급하면 게이트웨이 설정을 아무거나 바꿔 즉시 다시 읽게 한다 |
| 약관 | `--agree-tos`는 Let's Encrypt 가입자 약관 동의다 | 고객사 명의(메일 주소)로 동의하는 것이므로 적용 전에 고객사 확인을 받는다 |

## 7. 질문과 답

**Q1. Let's Encrypt는 무료인데 유료 인증서와 보안에 차이가 있는가.**
암호화 강도와 브라우저 신뢰는 같다. 차이는 검증 수준과 수명이다. Let's Encrypt는 도메인을 관리한다는 것만 확인하는 DV 인증서만 발급하고 수명이 90일(앞으로 45일)이다. 회사 실체를 확인하는 OV · EV가 필요하면 쓸 수 없다. 수명이 짧은 것은 약점이 아니라 의도다. 키가 유출됐을 때 피해 기간이 짧고, 자동화를 강제한다.

**Q2. 왜 HTTP-01이 아니라 DNS-01을 썼는가.**
HTTP-01은 CA가 도메인의 80번 포트로 직접 들어와 파일을 읽는다. 이 도메인은 평소 AWS를 가리키므로 대기 중인 Azure는 그 요청을 받을 수 없다. DNS-01은 TXT 레코드로 증명하므로 트래픽이 어디로 가든 상관없다. 대기 사이트가 전환 전에 미리 유효한 인증서를 갖고 있으려면 DNS-01이어야 한다.

**Q3. DNS 영역이 다른 팀(AWS) 소유인데 권한 문제는 어떻게 풀었는가.**
두 가지 방법이 있다. 하나는 AWS 팀이 `_acme-challenge.ticket…` TXT 레코드 하나만 바꿀 수 있는 IAM 역할을 만들고(Route 53의 레코드 이름 · 종류 조건 키), Azure 쪽 자동화가 OIDC 페더레이션으로 그 역할을 맡는 것이다. 장기 액세스 키가 없다. 다른 하나는 `_acme-challenge` 이름을 Azure DNS 영역으로 CNAME 위임해서 AWS 권한을 아예 받지 않는 것이다. 우리는 첫 번째로 시작하고, AWS API 의존을 없애야 하면 두 번째로 간다.

**Q4. 인증서를 Kubernetes Secret이 아니라 Key Vault에 둔 이유는.**
인증서의 수명을 클러스터의 수명과 떼어 놓기 위해서다. 대기 환경은 지웠다 다시 만들 수 있어야 하는데, Secret에 두면 그때마다 다시 발급받아야 하고 Let's Encrypt는 같은 이름으로 일주일에 5장까지만 준다. Key Vault에 두면 다시 만든 Application Gateway가 관리 ID로 바로 읽는다. 또 Application Gateway는 버전 없는 비밀 ID를 4시간마다 다시 읽으므로, 볼트에 새 버전을 넣는 것만으로 교체가 끝난다. Terraform 코드를 바꿀 필요가 없다.

**Q5. cert-manager와 Terraform이 관리하는 인증서를 같이 쓰면 무슨 일이 생기는가.**
Ingress에 `spec.tls`를 쓰면 AGIC가 Secret의 인증서를 게이트웨이에 올린다. 그런데 지금 코드는 `ssl_certificate`를 Terraform이 관리하므로 다음 apply에서 Terraform이 그 인증서를 지우려 하고, 리스너가 참조 중이라 실패한다. 또 `spec.tls`가 있으면 `appgw-ssl-certificate` 주석은 무시된다. 그래서 둘 중 하나만 써야 한다. cert-manager로 가려면 `ssl_certificate`를 `ignore_changes`에 넣어 AGIC에 넘겨야 한다.

**Q6. 갱신이 실패하면 어떻게 되는가. AWS 장애 중이라면.**
이미 게이트웨이에 올라간 인증서는 만료일까지 유효하다. 갱신은 수명의 1/3이 남았을 때 시작하고 매일 다시 시도하므로 90일 인증서 기준 30일의 여유가 있다. 워크플로 실패 알림과 별도의 만료 감시 두 겹으로 사람이 알게 된다. AWS 장애로 Route 53 변경 API가 안 되면 그 기간에는 갱신할 수 없지만 여유 기간 안에 복구되면 문제가 없다. 그 의존까지 없애려면 `_acme-challenge`를 Azure DNS로 위임한다.

**Q7. 90일마다 갱신이면 cron을 60일 간격으로 걸면 되지 않는가.**
안 된다. 첫째, 실패했을 때 다음 시도가 60일 뒤라 만료를 넘긴다. 둘째, Let's Encrypt가 수명을 2027년 64일, 2028년 45일로 줄인다. 고정 주기는 그때 깨진다. 그래서 "자주 확인하고, 남은 기간이 수명의 1/3보다 짧을 때만 갱신"으로 만든다. 확인은 매일 해도 Let's Encrypt를 부르지 않으므로 한도와 무관하다.

**Q8. 비용 절감 효과는 얼마이고, 그만한 가치가 있는가.**
인증서 값은 연 $69.99(와일드카드면 $299.99)가 0이 된다. 금액만 보면 작다. 대신 자동화를 만들고 감시하는 운영 부담이 생긴다. 가치는 금액보다 다른 데 있다. App Service Certificate는 갱신 때 도메인 재검증이 자동이 아니라서 DNS를 가진 AWS 팀의 손이 필요할 수 있고, 모든 공인 인증서의 수명이 2029년 47일로 줄어드는 흐름에서는 어차피 완전 자동 갱신 체계가 필요하다. 도메인이 여러 개로 늘어나는 고객사라면 절감액도 그만큼 커진다.

## 8. 출처

Let's Encrypt

- [L1] Rate Limits — https://letsencrypt.org/docs/rate-limits/
- [L2] Decreasing Certificate Lifetimes to 45 Days (2025-12-02) — https://letsencrypt.org/2025/12/02/from-90-to-45
- [L3] Profiles — https://letsencrypt.org/docs/profiles/
- [L4] Challenge Types — https://letsencrypt.org/docs/challenge-types/
- [L5] Certificate Authority Authorization (CAA) — https://letsencrypt.org/docs/caa/

cert-manager · ACME 클라이언트

- [C1] cert-manager, Route53 DNS01 — https://cert-manager.io/docs/configuration/acme/dns01/route53/
- [C2] cert-manager, AzureDNS DNS01 — https://cert-manager.io/docs/configuration/acme/dns01/azuredns/
- [C3] cert-manager, DNS01 (Delegated Domains) — https://cert-manager.io/docs/configuration/acme/dns01/
- [C4] certbot-dns-route53 — https://certbot-dns-route53.readthedocs.io/en/stable/
- [C5] lego, Azure DNS — https://go-acme.github.io/lego/dns/azuredns/
- [C6] cert-manager, Certificate resource — https://cert-manager.io/docs/usage/certificate/

Microsoft

- [M1] TLS termination with Azure Key Vault certificates — https://learn.microsoft.com/en-us/azure/application-gateway/key-vault-certs
- [M2] Application Gateway Ingress Controller annotations — https://learn.microsoft.com/en-us/azure/application-gateway/ingress-controller-annotations
- [M3] Use Let's Encrypt certificates with Application Gateway — https://learn.microsoft.com/en-us/azure/application-gateway/ingress-controller-letsencrypt-certificate-application-gateway
- [M4] Expose an AKS service over HTTP or HTTPS using Application Gateway — https://learn.microsoft.com/en-us/azure/application-gateway/ingress-controller-expose-service-over-http-https
- [M5] Manage App Service Certificates — https://learn.microsoft.com/en-us/azure/app-service/configure-ssl-app-service-certificate
- [M6] Key Vault, Azure RBAC 가이드(기본 제공 역할) — https://learn.microsoft.com/en-us/azure/key-vault/general/rbac-guide
- [M7] az keyvault certificate import — https://learn.microsoft.com/en-us/cli/azure/keyvault/certificate

AWS

- [A1] Route 53, IAM 정책 조건으로 세밀한 접근 제어 — https://docs.aws.amazon.com/Route53/latest/DeveloperGuide/specifying-conditions-route53.html
- [A2] AWS Certificate Manager 요금 — https://aws.amazon.com/certificate-manager/pricing/

GitHub

- [G1] Events that trigger workflows (schedule) — https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows
- [G2] Configuring OpenID Connect in Amazon Web Services — https://docs.github.com/en/actions/how-tos/secure-your-work/security-harden-deployments/oidc-in-aws
- [G3] OpenID Connect reference (subject claim) — https://docs.github.com/en/actions/reference/security/oidc

이 프로젝트의 코드

- `bootstrap-state/main-keyvault.tf`, `bootstrap-state/locals.tf` — 인증서 전용 Key Vault `kv-otu-ticket-cert`
- `core/modules/edge/main-tls.tf`, `main-appgw.tf`, `locals.tf`, `variables.tf` — 게이트웨이 관리 ID, `ssl_certificate`, `appgw_tls`
- `core/variables.tf` — `infra_appgw_tls`
- `global/locals.tf` — GitHub OIDC 앱과 페더레이션 subject
- 앱 저장소 `k8s/overlays/aks/ingress.yaml`, `k8s/overlays/aks-standby/kustomization.yaml`

### 확인 필요 목록

1. App Service Certificate 요금($69.99 · $299.99)이 지금도 같은지.
2. ACM 내보내기 가능 공인 인증서가 무료로 바뀐 시점과 조건.
3. Let's Encrypt 만료 알림 메일 종료 여부(공식 글 재확인).
4. DNS-PERSIST-01을 지금 쓸 수 있는지.
5. AKS OIDC 발급자를 AWS IAM OIDC 공급자로 등록해 cert-manager가 Route 53 역할을 맡는 구성(audience · `sub` 값 포함). 설계만 있다.
6. 레코드 이름 조건까지 넣은 IAM 정책으로 certbot · cert-manager가 그대로 동작하는지.
7. lego · acme.sh가 CNAME 위임된 영역에 TXT를 쓰는 방식(설계 (b)를 예약 작업에서 쓸 때).
8. Azure DNS 영역 요금.
9. Application Gateway v2 리스너의 ECDSA 인증서 지원 여부.
10. OpenSSL 3 기본 설정으로 만든 빈 암호 PFX를 `az keyvault certificate import`가 받는지.
11. GitHub 예약 워크플로 실패 알림의 수신자.
12. Key Vault 인증서 만료 임박 이벤트로 감시를 거는 구체적 방법.
13. AWS 장애 때 Route 53 변경 API의 가용성.
14. App Service Certificate를 지울 때 `AppServiceCertificateLock` 처리와 환불 조건.
15. `nyannyanpunch.cloud`에 CAA 레코드가 있는지(AWS 팀 확인).
