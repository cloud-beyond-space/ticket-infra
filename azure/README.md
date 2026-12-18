# azure

티켓 예매 서비스의 Azure(재해 복구 대상) Terraform 코드다. 저장소 README의 5계층(`00-iam` ~ `40-observability`)으로 나누기 전의 구조를 그대로 올렸다. 폴더 하나가 Terraform 상태 하나다(core · bootstrap-argocd는 환경마다 하나).

## 폴더

```text
azure/
├── bootstrap/          ① state 저장소   RG + Storage Account(ZRS) + 컨테이너 tfstate (로컬 state)
├── global/             ② CI ID         Entra ID 앱 + GitHub 페더레이션 자격 증명(ticket-infra · Ticket) + 구독 Owner
├── shared/             ③ 환경 공용      ACR (저장소 ticketing-backend · ticketing-frontend)
├── core/               ④ 환경별(dev · prod)
│   └── modules/
│       ├── network/      VNet 172.16.0.0/16, 서브넷 7개 + GatewaySubnet, NAT GW, 사설 DNS 영역, Site-to-Site VPN(AWS)
│       ├── edge/         Application Gateway (dev Standard_v2 · prod WAF_v2)
│       ├── platform/     AKS(system · user 노드 풀, AGIC, Key Vault CSI), 관리 ID, Log Analytics + Container Insights DCR
│       ├── data/         Key Vault, MySQL Flexible 8.4(GTID ON), Managed Redis, Blob, Private Endpoint, 백엔드 Workload Identity
│       └── integration/  Functions Flex, Event Grid 시스템 토픽, Communication Services + Email
└── bootstrap-argocd/   ⑤ 환경별         Argo CD + root Application (앱 저장소 cloud-beyond-space/Ticket 의 k8s/argocd)
```

| 서브넷 | 대역 | 용도 |
|---|---|---|
| GatewaySubnet | 172.16.0.0/27 | VPN Gateway (AWS Site-to-Site) |
| appgw | 172.16.1.0/24 | Application Gateway |
| apiserver | 172.16.2.0/24 | AKS API Server VNet Integration |
| user | 172.16.10.0/24 | 앱 노드 |
| system | 172.16.11.0/24 | 시스템 노드 |
| mysql | 172.16.20.0/28 | MySQL 위임 서브넷 |
| pe | 172.16.30.0/24 | Private Endpoint (Key Vault, Redis, Blob) |
| func | 172.16.40.0/24 | Functions VNet 통합 |

AKS Pod 대역 `192.168.0.0/17`, Service 대역 `192.168.128.0/17`(Azure CNI Overlay). AWS VPC(10.x)와 겹치지 않는다.

## 변수 파일

`*.tfvars`는 올리지 않는다. 예시 파일을 복사해서 쓴다.

```bash
cd azure/core
cp terraform.tfvars.example terraform.tfvars   # {MY_OBJECT_ID} 채우기
cp env.dev.tfvars.example env.dev.tfvars
cp env.prod.tfvars.example env.prod.tfvars
cd ../bootstrap-argocd
cp env.dev.tfvars.example env.dev.tfvars
cp env.prod.tfvars.example env.prod.tfvars
```

dev와 prod의 차이(노드 크기 · 개수, App Gateway SKU, MySQL · Redis SKU, AKS 티어 등)는 `env.{env}.tfvars`에만 있다.

## 실행 순서

도구: terraform, Azure CLI(`az login`), kubelogin. 구독은 각 `providers.tf`의 `subscription_id`(KDT13)다.

```bash
# ① 로컬 state
cd azure/bootstrap && terraform init && terraform apply

# ② CI ID (Entra ID 앱 등록 권한 필요). output github_actions → GitHub Secrets AZURE_CLIENT_ID · AZURE_TENANT_ID · AZURE_SUBSCRIPTION_ID
cd ../global && terraform init && terraform apply

# ③
cd ../shared && terraform init && terraform apply

# ④ Key Vault 방화벽 때문에 apply하는 곳의 공용 IP를 넘긴다(저장소에 적지 않는다)
#    처음 한 번: az provider register -n Microsoft.Communication && az provider register -n Microsoft.App
cd ../core
terraform init -backend-config=env.dev.backend.hcl
terraform apply -var-file=env.dev.tfvars -var "data_key_vault_allowed_ips=[\"$(curl -s https://ifconfig.me)\"]"

# ⑤
cd ../bootstrap-argocd
terraform init -backend-config=env.dev.backend.hcl
terraform apply -var-file=env.dev.tfvars

# kubectl 접속
az aks get-credentials -g OverTheUniverse-TicketService-dev-rg-core -n OverTheUniverse-TicketService-dev-aks-main
kubelogin convert-kubeconfig -l azurecli
```

삭제는 역순(⑤ → ④ → ③ → ② → ①)이다. `bootstrap`의 Storage Account는 `prevent_destroy`가 걸려 있다.

## Site-to-Site VPN (AWS ↔ Azure)

[Microsoft 가이드: AWS와 BGP로 연결](https://learn.microsoft.com/azure/vpn-gateway/vpn-gateway-howto-aws-bgp)과 같은 구성이다. 코드는 `core/modules/network/main-vpn.tf`.

- Azure: VPN Gateway active-active(공용 IP 2개) + BGP(ASN 65000). dev `VpnGw1AZ` · prod `VpnGw2AZ` (`env.{env}.tfvars`의 `infra_vpn`, 끄려면 `enabled = false`)
- AWS: Customer Gateway 2개(Azure 공용 IP 하나씩, BGP ASN은 Azure와 같은 65000), VPN 연결 2개(동적 라우팅), 터널 4개, Virtual Private Gateway ASN 64512

| 터널 키 | AWS 연결 | Azure 공용 IP | 터널 안쪽 대역 | AWS BGP | Azure BGP |
|---|---|---|---|---|---|
| i0t1 | 연결 1 터널 1 | 0 | 169.254.21.0/30 | 169.254.21.1 | 169.254.21.2 |
| i0t2 | 연결 1 터널 2 | 0 | 169.254.22.0/30 | 169.254.22.1 | 169.254.22.2 |
| i1t1 | 연결 2 터널 1 | 1 | 169.254.21.4/30 | 169.254.21.5 | 169.254.21.6 |
| i1t2 | 연결 2 터널 2 | 1 | 169.254.22.4/30 | 169.254.22.5 | 169.254.22.6 |

순서

1. `core` apply → VPN Gateway 생성(30~45분). `terraform output network`의 `vpn.public_ips`가 AWS Customer Gateway IP다.
2. AWS에서 Customer Gateway · VPN 연결을 만들고, 터널 안쪽 대역(`tunnel1_inside_cidr` · `tunnel2_inside_cidr`)을 위 표대로 맞춘다.
3. AWS 터널 바깥 IP 4개를 `env.{env}.tfvars`의 `infra_vpn_aws_tunnel_ips`에 넣는다.
4. PSK 4개는 파일에 적지 않고 환경 변수로 넘긴 뒤 다시 apply한다.
   ```bash
   export TF_VAR_infra_vpn_shared_keys='{"i0t1":"...","i0t2":"...","i1t1":"...","i1t2":"..."}'
   ```
   터널 IP가 있는데 PSK가 없으면 plan에서 멈춘다.

## 알아둘 것

- MySQL GTID(`gtid_mode`, `enforce_gtid_consistency` = ON)는 `core/modules/data/scripts/mysql-gtid.sh`가 az CLI로 한 단계씩 올린다. gtid_mode는 OFF → OFF_PERMISSIVE → ON_PERMISSIVE → ON 순서로만 바꿀 수 있다. az CLI가 있는 곳에서 apply한다.
- Korea Central MySQL Flexible은 가용 영역 1을 제공하지 않는다. tfvars의 MySQL zone은 2다.
- Container Insights는 MSI 방식이라 DCR · DCRA가 필요하다(`platform/main-monitor.tf`).
- `bootstrap-argocd`의 root Application은 앱 저장소(`cloud-beyond-space/Ticket`)의 `k8s/argocd` 디렉터리를 본다. 그 디렉터리(AKS overlay를 배포하는 Application)는 앱 저장소에 추가해야 한다. 없으면 root는 비어 있는 채로 동기화된다.
- `global`의 페더레이션 자격 증명은 subject 와일드카드가 안 된다. 저장소 2개(ticket-infra · Ticket) × subject 4개(main push · PR · environment dev · prod) × 형식 2개 = 16개를 만든다. 저장소나 environment를 추가하면 `global/locals.tf`에 넣고 다시 apply한다.
- 앱 매니페스트(AKS overlay `k8s/overlays/aks`)와 Argo CD Application(`k8s/argocd/ticket.yaml`)은 앱 저장소에 둔다. 로컬에서는 `apps/ticket`(fork)에 있다.
