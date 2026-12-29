# 55-dr-control-plane (DR 실행 VM 의 AWS 권한)

Azure 에 있는 DR 실행 VM(`azure/dr-control-plane`) 이 AWS 를 부를 IAM 역할. VM 관리 ID 토큰(Entra ID)으로 역할을 맡아서 장기 액세스 키가 없다.

| 만드는 것 | 내용 |
|---|---|
| IAM OIDC 공급자 | `https://sts.windows.net/<테넌트>/`, 대상 `api://AzureADTokenExchange` |
| IAM 역할 `overtheuniverse-ticketservice-iamrole-dr-control-plane` | 신뢰 조건: `aud` = 대상, `sub` = VM 관리 ID object ID. 팀 권한 상한(team-terraform-apply) 적용 |
| IAM 정책 | 판단 · 전환 · 복귀 스크립트가 부르는 API 만 (`datasources.tf` 의 `dr`). 쓰기는 범위 제한: RDS 스냅샷(팀 RDS), `PutMetricData`(DR/Test), NACL 규칙(기본 NACL, 훈련 때만) |
| EKS access entry | 역할 → 쿠버네티스 그룹 `dr-control-plane`. 정책 연결 없음 |
| EKS Role · Binding | `dr/control-plane/eks-rbac.yaml` 을 읽어 그대로 넣는다(`kubernetes_manifest`). apply 하는 사람은 EKS 클러스터 관리자여야 한다 |
| dr-monitor AKS 판 (B안, `monitor_enabled`) | AKS OIDC 공급자 + 역할 `...-iamrole-dr-monitor-aks`: `dr-diag/dr-monitor` 서비스 계정만, us-east-1 `DR/Test` 지표 올리기만 (`main-monitor.tf`) |
| 설정 파일 자동 채우기 | DR 실행 VM 역할에 S3 state 읽기(`aws/10-network` · `30-compute` · `50-edge` 세 개만, 비밀이 있는 20-data 는 제외), ELB 조회 |
| DR 경보 알림 끄기 · 켜기 | DR 실행 VM 역할에 추가. 이름이 `dr_alarm_prefix`(기본 `overtheuniverse-ticketservice-alarm-dr-`)로 시작하는 us-east-1 경보만 |

`enabled` · `monitor_enabled` 가 기본 false 라 값만 채워 apply 해도 아무것도 생기지 않는다. 둘은 따로 켤 수 있다. 공유 스택(00-iam, 30-compute)은 고치지 않는다.

## 순서

| 순서 | 누가 | 할 일 |
|---|---|---|
| 1 | DR 팀 | `azure/dr-control-plane` apply → `terraform output -json identity` 로 tenant_id · principal_id 확인 |
| 2 | AWS 담당 | `terraform.tfvars`(예시 복사) → `terraform init` → `plan`(enabled=false 면 변경 없음) → 검토 → `enabled = true` → `apply` |
| 3 | — | 따로 할 일 없음. 역할 이름이 고정이라 ARN 이 워크플로 · VM 설정 · dr-monitor 매니페스트에 이미 적혀 있다 |
| 4 | 자동 | GitHub Actions `dr/control-plane deploy` 가 VM 에 넣고 점검까지 한다 (수동 실행 또는 다음 main 푸시) |

## 권한 경계 (확인 필요)

팀 규칙대로 `team-terraform-apply` 를 권한 상한으로 붙인다. `dr-monitor` 주석에 "역할의 권한 경계가 서울 밖 호출을 막는다"고 되어 있다. 그 상한이 리전을 막으면 아래가 실패한다.

| 막히는 것 | 쓰는 곳 |
|---|---|
| Route 53 `GetHealthCheckStatus` (전역 서비스, us-east-1 엔드포인트) | 판단 1번, failover 9단계 |
| CloudWatch `GetMetricStatistics` us-east-1 (Route 53 지표) | 판단 6번 장애 시작 시각 |
| CloudWatch `DescribeAlarmHistory` us-east-1 | 감지 시각(T1) 기록 |
| CloudWatch `PutMetricData` us-east-1 (dr-monitor AKS 판 역할) | 복제 감시 지표 전체 |
| CloudWatch `Disable/EnableAlarmActions` us-east-1 | 전환 · 복귀 때 DR 경보 알림 |

AssumeRoleWithWebIdentity(STS us-east-1)는 신뢰 정책 쪽이라 상한과 무관하다. 상한 정책 내용을 AWS 담당과 확인하고, 막으면 이 역할만 다른 상한(`permissions_boundary_arn`)을 쓰거나 상한에 전역 서비스 · us-east-1 조회를 허용한다.

## 이미 있으면

- Entra ID OIDC 공급자는 계정에 URL 당 하나다. 이미 있으면 `terraform import 'aws_iam_openid_connect_provider.entra[0]' <ARN>`
