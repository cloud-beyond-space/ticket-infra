# dr-control-plane (DR 실행 VM)

DR 전환 · 복귀 스크립트(`dr/`)를 돌리는 Azure VM. 서울 리전 장애와 원인을 공유하지 않도록 Azure에 둔다(12-21 멘토링).

| 항목 | 값 |
|---|---|
| 리소스 그룹 | `<namespace>-rg-dr-ops` (팀 core 와 분리) |
| VM | VMSS 1대 (`Standard_B2s`, Ubuntu 22.04, 공인 IP 없음). VMSS 추가 요금은 없고 같은 크기 VM 1대 값(월 약 40달러) |
| 네트워크 | core VNet 에 서브넷 `172.16.50.0/28` 추가, core NAT 게이트웨이로만 나간다(고정 IP) |
| 접속 | Azure Bastion Developer(무료). 안 되는 지역이면 `bastion_sku = "None"` |
| 권한 | 사용자 할당 관리 ID 하나. Azure 역할과 AWS IAM 역할을 여기에만 준다(사람 계정이 아니라) |
| 도구 | cloud-init 이 설치: az, aws, kubectl, kubelogin, terraform, jq, dig, python3, git |

## 순서

| 순서 | 누가 | 할 일 |
|---|---|---|
| 1 | DR 팀 (Contributor) | `terraform.tfvars` 작성 → `terraform init -backend-config=env.dev.backend.hcl` → `plan` → `apply`. core VNet 에 서브넷을 추가하므로 팀장에게 알리고 한다 |
| 2 | Owner 권한자 | VM 관리 ID 역할 할당 (아래 "권한"). `identity_role_assignments` 로 apply 하거나 포털에서 준다. Contributor 는 역할 할당을 못 만든다 |
| 3 | AWS 담당 | IAM OIDC 공급자(Entra ID, `https://sts.windows.net/<tenant>/`), 역할 `dr-control-plane`(신뢰 조건 `sub` = 관리 ID principal_id, `aud` = `api://AzureADTokenExchange`), EKS access entry |
| 4 | DR 팀 | Bastion 으로 접속(사용자 `drops`, SSH 개인 키) → `/opt/dr-cp/dr-cp-setup.sh` → `~/.dr-cp.env` 채우기 → 다시 실행 |
| 5 | DR 팀 | 저장소 clone(`/opt/dr-cp/work/ticket-infra`), PC의 `dr-check.env` · `dr-verify.env` 복사 → `dr-cp-setup.sh --check` |

- cloud-init 은 첫 부팅에만 돈다(약 5분). 진행: `tail -f /var/log/cloud-init-output.log`, 끝나면 `/opt/dr-cp/READY`
- AWS 자격 증명은 `credential_process`(`/opt/dr-cp/aws-web-identity.sh`)로 매번 임시로 받는다. STS 는 us-east-1 을 써서 서울 장애 때도 받을 수 있다
- EKS · AKS API 는 공개 엔드포인트라 IP 허용 목록이 없다. Key Vault 는 VNet 의 Private Endpoint 로 닿는다. 백업 스토리지는 NAT IP 허용이 필요하다(`terraform output egress_ip`)

## 권한 (VM 관리 ID, 웜 기준)

상세 근거: 노션 "dr-control-plane 실행 권한 (AWS · Azure)"

| 대상 | 역할 |
|---|---|
| AKS 클러스터 | Azure Kubernetes Service Cluster User Role, Azure Kubernetes Service RBAC Writer (ticketing) |
| Azure MySQL 서버 | read_only 변경 · 조회 (사용자 지정 역할 또는 서버 범위 Contributor, 팀 결정) |
| AKS 노드 풀 | agentPools read · write (사용자 지정 역할 또는 클러스터 범위 Contributor, 팀 결정) |
| Application Gateway | Reader |
| core Key Vault | Key Vault Secrets User (+ 복제 계정 비밀 하나에 Secrets Officer) |
| 스위치 스토리지 | Storage Blob Data Contributor (`$web`) |
| core 리소스 그룹 | Monitoring Reader, 사설 DNS 영역 Reader |
