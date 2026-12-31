# 05-dr-ci (DR 팀 CI 역할)

GitHub Actions `dr/control-plane deploy` 가 `aws/55-dr-control-plane` 을 apply 할 때 맡는 IAM 역할 `overtheuniverse-ticketservice-iamrole-dr-ci`.
이 스택만 **AWS 담당이 처음 한 번** apply 한다. 그 뒤 DR 실행 VM(Azure)과 AWS 권한(55)은 워크플로 한 번 실행으로 같이 만들어진다.

| 만드는 것 | 내용 |
|---|---|
| IAM 역할 | ticket-infra 저장소 `environment: dev` 잡만 맡는다(GitHub OIDC, 00-iam 의 공급자 사용). 팀 권한 경계 적용 |
| 권한 | 55 스택 state 읽기 · 쓰기, 55 가 읽는 state 4개 읽기, 55 가 만드는 IAM 역할 2개 · 정책 1개 · OIDC 공급자만 관리(역할 생성 때 팀 권한 경계 필수), EKS access entry |
| 감시 파드 설치 권한 | `dr-probe` · `dr-monitor` 계정 비밀 만들기 · 읽기(`ticketing/dr/probe*`, `ticketing/dr/monitor*`), **RDS 관리자 비밀 읽기**(RDS 에 `dr_probe` 계정을 만든다), RDS 주소 · 지표 조회. `dr/control-plane/ci-agents.sh` 가 쓴다 |
| EKS access entry | 이 역할에 클러스터 관리자(AmazonEKSClusterAdminPolicy). EKS 안 Role(ClusterRole 포함)을 넣는 데 필요 |

```bash
terraform init && terraform plan && terraform apply
```

EKS 나 RDS 를 다시 만들면 이 스택도 다시 apply 한다(EKS access entry 가 사라지고 RDS 관리자 비밀의 ARN 이 바뀐다).

확인할 것
- 팀 권한 경계(`team-terraform-apply`)가 IAM 역할 · OIDC 공급자 생성, us-east-1 호출을 허용하는지
- tfstate 버킷 정책이 이 역할의 접근을 막지 않는지
- EKS API 엔드포인트가 공개(또는 GitHub 러너에서 닿음)인지. private 전용이면 55 스택의 EKS Role 부분이 실패한다
