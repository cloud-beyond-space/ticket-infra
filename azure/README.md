# azure

티켓 예매 서비스의 Azure(재해 복구 대상) Terraform 코드다. 저장소 README의 5계층(`00-iam` ~ `40-observability`)으로 나누기 전의 구조를 그대로 올렸다. 폴더 하나가 Terraform 상태 하나다(core · bootstrap-argocd는 환경마다 하나).

## 폴더

```text
azure/
├── bootstrap-state/    ① state 저장소   RG + Storage Account(ZRS) + 컨테이너 tfstate (로컬 state)
├── global/             ② CI ID         관리 ID kdt-github-action(ticket-infra · Ticket) + 워크플로별 관리 ID + GitHub 페더레이션 자격 증명 + 구독 역할
├── shared/             ③ 환경 공용      ACR (저장소 ticketing-backend · ticketing-frontend)
├── core/               ④ 서비스 환경(dev 하나)
│   └── modules/
│       ├── network/      VNet 172.16.0.0/16, 서브넷 7개 + GatewaySubnet, NAT GW, 사설 DNS 영역, Site-to-Site VPN(AWS), DNS Private Resolver
│       ├── edge/         Application Gateway (WAF_v2), 게이트웨이 관리 ID, Key Vault 인증서(선택)
│       ├── platform/     AKS(system · user 노드 풀, AGIC, Key Vault CSI), 관리 ID, Log Analytics + Container Insights DCR
│       ├── data/         Key Vault, MySQL Flexible 8.4(GTID ON, 복제 스크립트 · 경보), Managed Redis, Blob, Private Endpoint, 백엔드 Workload Identity
│       └── integration/  Functions Flex(장애 전환 함수), Communication Services + Email
├── cert/               HTTPS 인증서    인증서 전용 Key Vault kv-otu-ticket-cert(삭제 잠금) + Let's Encrypt 발급 → 볼트에 올린다. 갱신은 워크플로 azure.cert.renew.yml 이 매일 확인한다 → docs/https-letsencrypt.md
├── bootstrap-blob/     장기 보관        MySQL 주간 덤프를 5년 두는 Storage Account(ZRS) + 컨테이너 mysql-longterm-data. 환경과 상관없이 하나만 둔다
├── bootstrap-monitor-prometheus/ 모니터링  관리형 Prometheus(지표 저장소 · 수집 규칙 · 전송용 관리 ID). core 다음에 apply한다 → docs/prometheus-setup.md
├── bootstrap-argocd/   ⑤ 환경별         Argo CD + root Application (앱 저장소 cloud-beyond-space/Ticket 의 k8s/argocd)
└── functions/          자동 장애 전환 함수 코드(Java 21). Failover. 함수 앱 자체는 core/modules/integration 이 만든다 → functions/README.md
```

| 서브넷 | 대역 | 용도 |
|---|---|---|
| GatewaySubnet | 172.16.0.0/27 | VPN Gateway (AWS Site-to-Site) |
| appgw | 172.16.1.0/24 | Application Gateway |
| dnsresolver | 172.16.3.0/28 | DNS Private Resolver 인바운드 엔드포인트 (고정 IP 172.16.3.4, `infra_dns_resolver`로 켜고 끔) |
| apiserver | 172.16.2.0/24 | AKS API Server VNet Integration |
| user | 172.16.10.0/24 | 앱 노드 |
| system | 172.16.11.0/24 | 시스템 노드 |
| mysql | 172.16.20.0/28 | MySQL 위임 서브넷 |
| pe | 172.16.30.0/24 | Private Endpoint (Key Vault, Redis, Blob) |
| func | 172.16.40.0/24 | Functions VNet 통합 |

NSG는 appgw · user · system · mysql · pe 에 붙인다(`network/main-nsg.tf`, 규칙은 `network/locals.tf`의 `nsg_rule`). 들어오는 방향만 제한하고 나머지는 막는다. GatewaySubnet은 Azure가 NSG를 지원하지 않아 붙이지 않는다. 새 포트나 새 출발지가 필요하면 `nsg_rule`에 추가한다.

AKS Pod 대역 `192.168.0.0/17`, Service 대역 `192.168.128.0/17`(Azure CNI Overlay). AWS VPC(10.x)와 겹치지 않는다.

## 변수 파일

`*.tfvars`는 올리지 않는다. 예시 파일을 복사해서 쓴다. `core/env.dev.tfvars`만 예외로 git에 있다(비밀 값 없음).

```bash
cd azure/core
cp terraform.tfvars.example terraform.tfvars   # 관리자 object ID 채우기. env.dev.tfvars 는 git 에 있다
cd ../bootstrap-argocd
cp env.dev.tfvars.example env.dev.tfvars
```

환경은 dev 하나다. 크기(노드 크기 · 개수, App Gateway SKU, MySQL · Redis SKU, AKS 티어 등)는 `env.dev.tfvars`에만 있다. DR 때 키울 값을 담는 파일은 아직 없다. 지금 장애 조치 스크립트는 개수만 늘린다(노드 · 파드).

## 실행 순서

도구: terraform, Azure CLI(`az login`), kubelogin. 구독은 각 `providers.tf`의 `subscription_id`(KDT13)다.

```bash
# ① 로컬 state
cd azure/bootstrap-state && terraform init && terraform apply

# ② CI ID. output github_actions → Ticket 저장소 Secrets AZURE_CLIENT_ID · AZURE_TENANT_ID · AZURE_SUBSCRIPTION_ID
#    output workflow_client_ids → ticket-infra 저장소 Secrets AZURE_SHARED_PLAN_CLIENT_ID · AZURE_SHARED_APPLY_CLIENT_ID · AZURE_CERT_RENEW_CLIENT_ID · AZURE_CORE_PLAN_CLIENT_ID
#    output github_actions.client_id → ticket-infra 저장소 Secret AZURE_CORE_APPLY_CLIENT_ID (core apply 는 kdt-github-action 으로 한다)
cd ../global && terraform init && terraform apply

# ③
cd ../shared && terraform init && terraform apply

# ④-0 DR 스위치 · 점검 페이지. core 가 이 state에서 502 오류 페이지 주소를 읽으므로 먼저 apply한다. 지울 때는 core 를 먼저 지운다
cd ../dr-switch
terraform init -backend-config=env.dev.backend.hcl
terraform apply

# ④
#    처음 한 번: az provider register -n Microsoft.Communication && az provider register -n Microsoft.App
cd ../core
terraform init -backend-config=env.dev.backend.hcl
terraform apply -var-file=env.dev.tfvars

# ⑤
cd ../bootstrap-argocd
terraform init -backend-config=env.dev.backend.hcl
terraform apply -var-file=env.dev.tfvars

# kubectl 접속
az aks get-credentials -g OverTheUniverse-TicketService-dev-rg-core -n OverTheUniverse-TicketService-dev-aks-main
kubelogin convert-kubeconfig -l azurecli
```

삭제는 역순(⑤ → ④ → ③ → ② → ①)이다. `bootstrap-state`의 Storage Account와 `cert`의 인증서 Key Vault는 `prevent_destroy`가 걸려 있다.

## Site-to-Site VPN (AWS ↔ Azure)

정적 경로 · IKEv2 · 터널 2개 구성이다. 경로를 자동으로 주고받지 않고 양쪽이 상대 대역을 직접 적는다. 코드는 `core/modules/network/main-vpn.tf`, 설정은 `core/modules/network/locals.tf`의 `vpn`.

- Azure: VPN Gateway active-standby(공용 IP 1개). `VpnGw1AZ`(Generation1) (`env.{env}.tfvars`의 `infra_vpn`, 끄려면 `enabled = false`). 게이트웨이 인스턴스는 2대지만 한 대만 터널을 맺고, 장애가 나면 같은 공용 IP로 넘어간다.
- AWS: Customer Gateway 1개(Azure 공용 IP), VPN 연결 1개(정적 경로), 터널 2개. 정적 경로의 대상은 Azure VNet 대역이다.
- Azure는 AWS 터널마다 로컬 네트워크 게이트웨이와 연결을 하나씩 만든다. 두 로컬 네트워크 게이트웨이 모두 주소 공간이 AWS VPC 대역(`infra_vpn.aws_cidrs`)이다.

| 항목 | 값 |
|---|---|
| Azure VNet 대역 (AWS 정적 경로에 넣는 값) | 172.16.0.0/16 |
| AWS VPC 대역 (`infra_vpn.aws_cidrs`) | 10.0.0.0/16 |
| 터널 키 | `t1` · `t2` (AWS VPN 연결의 터널 1 · 2) |
| 암호화 | IPsec, IKEv2, 터널별 사전 공유 키(PSK) |

순서

1. `core` apply → VPN Gateway 생성(30~45분). `terraform output -json aws_handoff`의 `vpn.public_ip`가 AWS Customer Gateway IP이고 `vpn.azure_cidrs`가 AWS 정적 경로에 넣을 대역이다(`terraform output network`의 `vpn`과 같은 값).
2. AWS에서 Customer Gateway 1개와 VPN 연결 1개(정적 경로, 터널 2개)를 만들고 정적 경로에 `vpn.azure_cidrs`를 넣는다.
3. AWS 터널 바깥 IP 2개를 `env.{env}.tfvars`의 `infra_vpn_aws_tunnel_ips`에 `t1` · `t2` 키로 넣는다. 비어 있으면 VPN Gateway만 만들어진다.
4. PSK 2개는 파일에 적지 않고 환경 변수로 넘긴 뒤 다시 apply한다.
   ```bash
   export TF_VAR_infra_vpn_shared_keys='{"t1":"...","t2":"..."}'
   ```
   터널 IP가 있는데 PSK가 없으면 plan에서 멈춘다. `vpn.tunnels.{t1|t2}.connected`로 연결을 만든 터널을 확인한다.

## Point-to-Site VPN (팀원 PC → Azure 사설망)

DR 실행 VM(`dr-control-plane`)의 dr-watch 화면(`dr/watch`)을 인터넷에 내놓지 않고 볼 때 쓴다. 위 VPN Gateway에 설정만 더하고 게이트웨이를 새로 만들지 않는다. 코드는 `core/modules/network/main-vpn.tf`의 `vpn_client_configuration`, 설정은 `core/modules/network/locals.tf`의 `vpn.p2s`.

- 로그인: Microsoft Entra ID(팀 계정). Microsoft가 등록해 둔 Azure VPN 클라이언트 앱을 써서 테넌트에 따로 등록 · 동의할 것이 없다.
- 터널: OpenVPN (Entra ID 인증은 OpenVPN 만 지원한다).
- 접속한 PC는 VNet 까지만 닿는다. BGP를 쓰지 않아 VPN 너머 AWS 대역은 PC에 전달되지 않는다.

순서

1. `env.{env}.tfvars`의 `infra_vpn_p2s.enabled = true` 로 바꾸고 `core` apply. 접속 대역은 `terraform output -json network`의 `vpn.p2s_cidrs`.
2. `dr-control-plane`의 `terraform.tfvars`에 `dr_watch = { enabled = true, source_cidrs = [<위 대역>] }` 를 넣고 apply. VM 서브넷에 NSG가 붙어 그 대역에서만 dr-watch 포트(8787)로 들어온다.
3. 팀원 PC에 Azure VPN 클라이언트를 설치하고, 포털의 VPN Gateway → 지점 및 사이트 간 구성에서 받은 프로필을 가져와 팀 계정으로 로그인한다.
4. 브라우저에서 VM 사설 주소의 8787 포트를 연다.

확인하지 못한 것: 실제 로그인(게이트웨이가 있어야 한다), 이미 떠 있는 게이트웨이에 이 설정을 더할 때 Site-to-Site 터널이 끊기는지(공식 문서에 없다). 게이트웨이를 처음 만들 때 같이 켜면 뒤의 걱정은 없다.

## AWS 연동 (warm standby)

평소에는 AWS가 주 사이트이고 Azure는 대기한다. 아래 기능은 전부 `env.{env}.tfvars`의 스위치로 켠다. AWS 값이 없어도 apply되도록 기본은 꺼져 있다.

| 기능 | 스위치 | 켜기 전에 필요한 것 | 코드 |
|---|---|---|---|
| DNS Private Resolver (AWS → Azure 이름 풀이, 고정 IP 172.16.3.4) | `infra_dns_resolver.enabled` | 없음 (켜져 있음) | `network/main-dns-resolver.tf` |
| MySQL 파라미터(`sql_generate_invisible_primary_key` OFF, binlog 보관) | 항상 적용. `data_mysql.binlog_expire_logs_seconds` | 없음 | `data/main-mysql.tf` |
| MySQL 복제 경보(지연 · IO · SQL 스레드) | `data_mysql_alert.enabled`, 수신 주소 `TF_VAR_data_alert_emails` | RDS 복제를 건 뒤. 전환 후에는 끈다 | `data/main-alert.tf` |
| AKS 지표 수집(관리형 Prometheus) | `infra_aks_monitor_metrics_enabled` | `bootstrap-monitor-prometheus` 스택 apply, 노드 메모리 여유 | `platform/main-aks.tf` |
| Application Gateway HTTPS 인증서 | `infra_appgw_tls` | 인증서를 둔 별도 Key Vault | `edge/main-tls.tf` |

AWS 팀에 넘길 값은 한 번에 본다(비밀 없음). 꺼져 있는 기능의 값은 null이다.

```bash
terraform output -json aws_handoff   # vpn · azure_source_cidrs · dns_resolver · mysql_host
```

켜는 순서

1. 스위치를 모두 끈 채 `core` apply. VPN Gateway · DNS Resolver · 함수 앱이 생긴다. `aws_handoff`의 `vpn` · `dns_resolver`를 AWS 팀에 넘긴다.
2. VPN 연결(아래 절). AWS는 Route 53 Resolver 전달 규칙으로 `dns_resolver.forward_zones`를 172.16.3.4로 보낸다. 영역은 `mysql.database.azure.com` 하나다.
3. MySQL 복제. `terraform output mysql_replication_env`의 값(RG · SERVER · KEY_VAULT)과 RDS 접속 값을 환경 변수로 넘겨 `core/modules/data/scripts/mysql-replication-start.sh`를 실행한다(사용법은 스크립트 머리말). 상태는 `mysql-replication-status.sh`. 그 뒤 `data_mysql_alert.enabled = true`.

전환(failover) 때는 `mysql-replication-stop.sh`로 복제를 끊고 `data_mysql_alert`를 끈다.

## 알아둘 것

- 전환 뒤 사용자와 App Gateway 공인 IP로 직접 오는 요청은 CloudFront WAF를 거치지 않는다. 그래서 게이트웨이에 WAF를 둔다(`edge/main-appgw.tf`, 값은 `infra_appgw_waf`). 관리 규칙 2.2 · Host 제한(공인 IP 접속은 403) · IP별 요청 수 제한(전체 5분 2000, 로그인 · 가입 1분 30)을 건다. `mode = "Detection"`은 기록만 하므로 Log Analytics의 WAF 로그로 정상 요청이 걸리는지 본 뒤 `Prevention`으로 바꾼다. 평소와 전환 뒤의 설정이 같아 전환 때 바꿀 것이 없다. 80 · 443은 NSG로 닫지 않는다(Route 53 상태 확인과 사용자가 들어와야 한다).
- Application Gateway에 사용자 할당 관리 ID가 붙는다. AGIC 애드온 ID에 그 ID에 대한 `Managed Identity Operator` 역할이 필요할 수 있다(확인 필요, platform 모듈에 아직 없음). AGIC가 403 LinkedAuthorizationFailed 를 내면 이 역할을 추가한다.
- HTTPS를 켜면 Ingress에 `appgw.ingress.kubernetes.io/appgw-ssl-certificate: appgw-tls` 주석을 쓰고 `spec.tls`는 쓰지 않는다(`edge/main-tls.tf` 머리말).
- RDS 쪽 `lower_case_table_names`는 1이어야 한다(Azure 기본값이 1이고 서버를 만든 뒤에는 못 바꾼다).

- MySQL GTID(`gtid_mode`, `enforce_gtid_consistency` = ON)는 `core/modules/data/scripts/mysql-gtid.sh`가 az CLI로 한 단계씩 올린다. gtid_mode는 OFF → OFF_PERMISSIVE → ON_PERMISSIVE → ON 순서로만 바꿀 수 있다. az CLI가 있는 곳에서 apply한다.
- Korea Central MySQL Flexible은 가용 영역 1을 제공하지 않는다. tfvars의 MySQL zone은 2다.
- Container Insights는 MSI 방식이라 DCR · DCRA가 필요하다(`platform/main-monitor.tf`).
- `bootstrap-argocd`의 root Application은 앱 저장소(`cloud-beyond-space/Ticket`)의 `k8s/argocd` 디렉터리를 본다. 그 디렉터리(AKS overlay를 배포하는 Application)는 앱 저장소에 추가해야 한다. 없으면 root는 비어 있는 채로 동기화된다.
- `global`의 페더레이션 자격 증명은 subject 와일드카드가 안 된다. 저장소 2개(ticket-infra · Ticket) × subject 3개(main push · PR · environment dev) = 6개를 만든다. 저장소나 environment를 추가하면 `global/locals.tf`에 넣고 다시 apply한다.
- 앱 매니페스트(AKS overlay `k8s/overlays/aks`)와 Argo CD Application(`k8s/argocd/ticket.yaml`)은 앱 저장소에 둔다. 로컬에서는 `apps/ticket`(fork)에 있다.
