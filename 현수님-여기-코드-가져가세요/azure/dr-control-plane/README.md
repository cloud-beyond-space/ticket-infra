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

## GitHub Actions 로 한 번에 (권장)

`dr/control-plane deploy` (`azure/ci/ticket-infra/.github/workflows/dr.control-plane.deploy.yml`) 가 main 푸시(`azure/dr-control-plane/**`, `dr/**`) 또는 수동 실행으로 아래를 다 한다. 끝나면 VM 에서 바로 DR 스크립트를 돌릴 수 있다.

| 단계 | 내용 |
|---|---|
| 1 | 이 스택 apply (`assign_roles = true`): VMSS 1대 + 관리 ID 역할 |
| 2 | AKS kube-system 에 AGIC 전용 Role (`dr/control-plane/aks-rbac.yaml`) |
| 3 | Run Command 로 VM 설정: `~/.dr-cp.env`, 저장소를 이번 커밋으로, `dr-check.env` · `dr-verify.env`, `dr-cp-setup.sh --check` (사전 점검까지) |

필수 저장소 변수는 없다. `dr-check.env` · `dr-verify.env` 는 VM 이 IaC 결과로 자동으로 채운다(`dr/control-plane/gen-env.py`: Azure 값은 워크플로가 core · dr-switch state 에서 넘기고, AWS 값은 VM 이 S3 state(10-network · 30-compute · 50-edge) · API 로 읽는다). 선택 변수: `DR_CP_SSH_KEY_READERS`(접속할 사람 object ID JSON 목록), `DR_ENV_OVERRIDES`(바꿀 값만 `KEY=VALUE` 줄로, 예 `DECLARE_WAIT_MIN=0`). AWS 역할은 이름이 고정이라 ARN 을 워크플로에 적어 두었다. AWS 담당이 `aws/55-dr-control-plane` 을 apply 하기 전에는 AWS 항목이 WARN 으로 남고, apply 뒤 다음 실행에서 이어진다. 저장소는 VM 에 토큰 없이 남고(받을 때만 잡 토큰 사용), 코드가 바뀌면 다음 실행 때 맞춰진다.

아래 순서는 손으로 할 때다.

## 순서

| 순서 | 누가 | 할 일 |
|---|---|---|
| 1 | DR 팀 (Contributor) | `terraform.tfvars` 작성 → `terraform init -backend-config=env.dev.backend.hcl` → `plan` → `apply`. core VNet 에 서브넷을 추가하므로 팀장에게 알리고 한다 |
| 2 | Owner 권한자 | VM 관리 ID 역할: `terraform apply -var assign_roles=true` (`main-roles.tf`, 사용자 지정 역할 1개 + 기본 역할 4개). Contributor 는 역할 할당을 못 만든다 |
| 3 | AWS 담당 · DR 팀 | `aws/55-dr-control-plane` apply(IAM OIDC 공급자 · 역할 · EKS access entry, 기본 꺼짐) → `kubectl --context dr-aws apply -f dr/control-plane/eks-rbac.yaml` |
| 4 | DR 팀 | Bastion 으로 접속(사용자 `drops`, 인증 "Azure Key Vault 의 SSH 개인 키" → `terraform output ssh_key_vault` 의 Key Vault · 비밀) → `/opt/dr-cp/dr-cp-setup.sh` → `~/.dr-cp.env` 채우기 → 다시 실행 |
| 5 | DR 팀 | 저장소 clone(`/opt/dr-cp/work/ticket-infra`), PC의 `dr-check.env` · `dr-verify.env` 복사 → `dr-cp-setup.sh --check` |

- cloud-init 은 첫 부팅에만 돈다(약 5분). 진행: `tail -f /var/log/cloud-init-output.log`, 끝나면 `/opt/dr-cp/READY`
- AWS 자격 증명은 `credential_process`(`/opt/dr-cp/aws-web-identity.sh`)로 매번 임시로 받는다. STS 는 us-east-1 을 써서 서울 장애 때도 받을 수 있다
- EKS · AKS API 는 공개 엔드포인트라 IP 허용 목록이 없다. Key Vault 는 VNet 의 Private Endpoint 로 닿는다. 백업 스토리지는 NAT IP 허용이 필요하다(`terraform output egress_ip`)

## 권한 (VM 관리 ID, 웜 기준)

`main-roles.tf` (`assign_roles = true` 일 때). 상세 근거: 노션 "dr-control-plane 실행 권한 (AWS · Azure)"

| 범위 | 역할 |
|---|---|
| core 리소스 그룹 | 사용자 지정 `dr-control-plane-operator`: MySQL read_only 변경, AKS 자격 증명 · 노드 풀 증설 · 노드 조회, App Gateway 백엔드 상태, 사설 DNS 조회 |
| core 리소스 그룹 | Monitoring Reader |
| AKS `ticketing` 네임스페이스 | Azure Kubernetes Service RBAC Writer |
| core Key Vault | Key Vault Secrets Officer |
| 스위치 스토리지 `$web` | Storage Blob Data Contributor |

AGIC(`kube-system/ingress-appgw-deployment`) 하나만 로그 읽기 · 다시 띄우기: 쿠버네티스 Role `dr/control-plane/aks-rbac.yaml` (CI 가 적용).

AWS 쪽은 `aws/55-dr-control-plane`, EKS 안 권한은 `dr/control-plane/eks-rbac.yaml`.

## SSH 키 (Bastion 이 Key Vault 에서 바로 사용)

키 파일을 아무에게도 주지 않는다. `main-ssh.tf` 가 키 쌍을 만들어 공개 키는 VMSS 에, 개인 키는 전용 Key Vault(`kv-drcp-<env>-<접미사>`) 비밀 `drops-ssh-private-key` 에만 넣는다.

| 할 일 | 방법 |
|---|---|
| 접속 | 포털 → VMSS 인스턴스 → 연결 → Bastion → 사용자 `drops`, 인증 "Azure Key Vault 의 SSH 개인 키" → Key Vault · 비밀 선택 |
| 접속할 사람 추가 · 제거 | `ssh_key_readers`(object ID 목록)에 넣고 빼서 apply. Key Vault Secrets User + Reader 를 준다 |
| 키 바꾸기 | `terraform apply -replace=tls_private_key.ssh` (VMSS 공개 키와 비밀이 같이 바뀐다) |

- 개인 키는 tfstate 에도 남는다(state 저장소는 Owner 급만 접근)
- Key Vault 는 네트워크를 열고 RBAC 으로만 막는다(Bastion 이 접속하는 사람 쪽에서 읽는다)

