# dr-control-plane (DR 실행 VM)

DR 전환 · 복귀 스크립트(`dr/`)를 돌리는 Azure VM. 서울 리전 장애와 원인을 공유하지 않도록 Azure에 둔다(12-21 멘토링).

| 항목 | 값 |
|---|---|
| 리소스 그룹 | `<namespace>-rg-dr-ops`. `azure/global` 이 만든다 |
| VM | VMSS 1대 (`Standard_B2s_v2`, Ubuntu 22.04, 공인 IP 없음). VMSS 추가 요금은 없고 같은 크기 VM 1대 값 |
| 네트워크 | core VNet 에 서브넷 `172.16.50.0/28` 추가, core NAT 게이트웨이로만 나간다(고정 IP) |
| 접속 | Azure Bastion Developer(무료). 안 되는 지역이면 `bastion_sku = "None"` |
| 권한 | 사용자 할당 관리 ID 하나. ID와 Azure 역할은 `azure/global` 이 만들고 여기서는 붙이기만 한다. AWS IAM 역할도 이 ID에만 준다 |
| 도구 | cloud-init 이 설치: az, aws, kubectl, kubelogin, terraform, jq, dig, python3, git |

## 먼저 할 일

역할을 줄 수 있는 사람이 PC에서 `azure/global` 을 apply 한다. 리소스 그룹, 관리 ID, 역할이 만들어진다. 처음 한 번만 하면 되고, VM을 지웠다 다시 올려도 남아 있다.

## GitHub Actions 로 한 번에 (권장)

`dr/control-plane deploy` (`azure/ci/ticket-infra/.github/workflows/dr.control-plane.deploy.yml`) 가 main 푸시(`azure/dr-control-plane/**`, `dr/**`) 또는 수동 실행으로 아래를 다 한다. 끝나면 VM 에서 바로 DR 스크립트를 돌릴 수 있다.

| 단계 | 내용 |
|---|---|
| 1 | 이 스택 apply: VMSS 1대 |
| 2 | AKS 권한 (`dr/control-plane/aks-rbac.yaml`): kube-system 의 AGIC 하나, `ticketing` 네임스페이스 |
| 2-1 | 감시 파드가 없으면 설치(`dr/control-plane/ci-agents.sh`): EKS `dr-probe`, AKS `dr-monitor`. 스위치 ALLOW · 복제 정상 · Azure read_only ON 일 때만. 아니면 경고만 남고, 복제를 건 뒤 다시 실행하면 이어진다 |
| 3 | Run Command 로 VM 설정: `~/.dr-cp.env`, 저장소를 이번 커밋으로, `dr-check.env` · `dr-verify.env`, `dr-cp-setup.sh --check` (사전 점검까지) |

필수 저장소 변수는 없다. `dr-check.env` · `dr-verify.env` 는 VM 이 IaC 결과로 자동으로 채운다(`dr/control-plane/gen-env.py`: Azure 값은 워크플로가 core · dr-switch state 에서 넘기고, AWS 값은 VM 이 S3 state(10-network · 30-compute · 50-edge) · API 로 읽는다). 선택 변수: `DR_CP_SSH_KEY_READERS`(접속할 사람 object ID JSON 목록), `DR_ENV_OVERRIDES`(바꿀 값만 `KEY=VALUE` 줄로, 예 `DECLARE_WAIT_MIN=0`). AWS 역할은 이름이 고정이라 ARN 을 워크플로에 적어 두었다. AWS 담당이 `aws/55-dr-control-plane` 을 apply 하기 전에는 AWS 항목이 WARN 으로 남고, apply 뒤 다음 실행에서 이어진다. 저장소는 VM 에 토큰 없이 남고(받을 때만 잡 토큰 사용), 코드가 바뀌면 다음 실행 때 맞춰진다.

apply 는 GitHub Actions 로만 한다. SSH 키를 Key Vault 에 넣는 역할이 `kdt-github-action` 에만 있다.

## 알아 둘 것

- cloud-init 은 첫 부팅에만 돈다(약 5분). 진행: `tail -f /var/log/cloud-init-output.log`, 끝나면 `/opt/dr-cp/READY`
- AWS 자격 증명은 `credential_process`(`/opt/dr-cp/aws-web-identity.sh`)로 매번 임시로 받는다. STS 는 us-east-1 을 써서 서울 장애 때도 받을 수 있다
- EKS · AKS API 는 공개 엔드포인트라 IP 허용 목록이 없다. Key Vault 는 VNet 의 Private Endpoint 로 닿는다. 백업 스토리지는 NAT IP 허용이 필요하다(`terraform output egress_ip`)

## 권한 (VM 관리 ID, 웜 기준)

`azure/global/main-dr-control-plane.tf` 와 `azure/global/locals-app.tf` 의 `dr_control_plane` 항목. 상세 근거: 노션 "dr-control-plane 실행 권한 (AWS · Azure)"

| 범위 | 역할 |
|---|---|
| core 리소스 그룹 | 사용자 지정 `OverTheUniverse-TicketService-dev-dr-control-plane-operator`: MySQL read_only 변경, AKS 자격 증명 · 노드 풀 증설 · 노드 조회, App Gateway 백엔드 상태, 사설 DNS 조회 |
| core 리소스 그룹 | Monitoring Reader, Key Vault Secrets Officer |
| 스위치 스토리지 `$web` | Storage Blob Data Contributor |
| AKS `ticketing` 네임스페이스 | 쿠버네티스 ClusterRole `edit` (`dr/control-plane/aks-rbac.yaml`) |
| AKS `kube-system` | AGIC Deployment 하나의 다시 띄우기와 로그 읽기 (`dr/control-plane/aks-rbac.yaml`) |

AWS 쪽은 `aws/55-dr-control-plane`, EKS 안 권한은 `dr/control-plane/eks-rbac.yaml`.

## SSH 키 (Bastion 이 Key Vault 에서 바로 사용)

키 파일을 아무에게도 주지 않는다. `main-ssh.tf` 가 키 쌍을 만들어 공개 키는 VMSS 에, 개인 키는 전용 Key Vault(`kv-drcp-<env>-<접미사>`) 비밀 `drops-ssh-private-key` 에만 넣는다.

| 할 일 | 방법 |
|---|---|
| 접속 | 포털 → VMSS 인스턴스 → 연결 → Bastion → 사용자 `drops`, 인증 "Azure Key Vault 의 SSH 개인 키" → Key Vault · 비밀 선택 |
| 접속할 사람 추가 · 제거 | `azure/global` 의 `admin_object_ids` 에 넣고 빼서 apply. AKS · core Key Vault 관리자 권한도 같이 바뀐다 |
| 키 바꾸기 | `terraform apply -replace=tls_private_key.ssh` (VMSS 공개 키와 비밀이 같이 바뀐다) |

- 개인 키는 tfstate 에도 남는다(state 저장소는 Owner 급만 접근)
- Key Vault 는 네트워크를 열고 RBAC 으로만 막는다(Bastion 이 접속하는 사람 쪽에서 읽는다)

