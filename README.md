# 인프라 저장소

AWS2팀 구름너머 우주로의 최종 프로젝트 인프라 코드다. 티켓 예매 사이트를 AWS에 두고 Azure로 재해 복구한다. 앱 코드는 다른 저장소에 있다.

## 폴더

```
aws/     AWS 자원
azure/   Azure 자원
modules/ 여러 곳에서 같이 쓰는 코드
```

`aws`와 `azure` 아래는 같은 다섯 계층이다. 폴더 하나가 Terraform 상태 하나다.

| 폴더 | 내용 |
|---|---|
| 00-iam | 계정, 역할, 권한 |
| 10-network | 기본 네트워크, 클라우드 간 연결 |
| 20-data | 데이터베이스, 캐시, 백업 |
| 30-compute | 앱 실행 환경, 접속 입구 |
| 40-observability | 모니터링 |

AWS에는 다른 클라우드나 앱 배포가 먼저 있어야 적용할 수 있는 계층이 네 개 더 있다. 앞의 다섯 계층과 상태를 나눠 두어, 준비가 안 된 동안에는 적용하지 않고 둘 수 있다.

| 폴더 | 내용 | 먼저 있어야 하는 것 |
|---|---|---|
| aws/35-platform | 클러스터 안에 설치하는 것: AWS Load Balancer Controller (Helm) | 30-compute, 실행하는 사람이 클러스터 관리자일 것 |
| aws/36-argocd | 클러스터 안에 설치하는 것: Argo CD (Helm) | 30-compute, 실행하는 사람이 클러스터 관리자일 것 |
| aws/15-vpn | Site-to-Site VPN, Azure로 가는 경로, 터널 경보 | Azure VPN Gateway의 공인 IP |
| aws/50-edge | Route 53, 인증서, CloudFront, WAF, 상태 확인, 장애 조치 레코드 | 도메인, 앱 배포(ALB), Azure Application Gateway의 공인 IP |

AWS 적용 순서는 10-network, 00-iam, 20-data, 30-compute, 35-platform, 36-argocd, 40-observability, 15-vpn, 50-edge다. 15-vpn은 10-network와 20-data의 출력을 읽으므로 번호와 달리 그 뒤에 적용한다. 20-data는 00-iam의 출력(AWS Backup 역할)을 읽으므로 00-iam 뒤에 적용한다.

다른 팀이 줘야 하는 값(IP, 도메인 등)은 코드에 적지 않고 변수로 받는다. 각 폴더의 `terraform.tfvars.example`을 `terraform.tfvars`로 복사해 채운다.

다른 계층이 만든 값은 그 계층의 `output`을 `terraform_remote_state`로 읽어서 쓴다. IP나 주소를 손으로 옮겨 적지 않는다.

## 작업 순서

1. 아침 회의 뒤에 `main`을 자기 브랜치로 가져온다.
   ```
   git fetch origin
   git merge origin/main
   ```
2. 자기 브랜치에서 작업한다.
3. `terraform plan`으로 무엇이 바뀌는지 본다.
4. `main`으로 PR을 올리고 plan 결과를 붙인다.
5. 짝이 1차 리뷰를 한다.
6. 팀장이 승인하고 병합한다.
7. 다시 1번으로 간다.

PR은 Jira 카드 하나가 끝날 때마다 올린다. 여러 작업을 한 PR에 모으지 않는다.

## 올리면 안 되는 것

- 비밀번호, 액세스 키, 토큰
- `*.tfvars` (예시는 `*.tfvars.example`로 올린다)
- `*.tfstate`

## 앱 배포 (AWS)

Terraform은 인프라까지만 만든다. 앱은 `deploy/aws/`의 스크립트로 올린다.

1. 앱 저장소(Ticket)의 루트에서 이미지를 빌드해 ECR에 올린다: `bash <이 저장소>/deploy/aws/build-push.sh`
2. 이 저장소의 루트에서 배포한다: `bash deploy/aws/apply.sh <이미지 태그> [앱 저장소의 브랜치나 전체 커밋 해시]`

`apply.sh`는 RDS 주소 같은 값을 `terraform output`에서 읽고, DB 계정을 만든 뒤 매니페스트를 적용한다. 비밀번호는 Secrets Manager에서 읽어 넘기며 화면에 출력하지 않는다.

## 주의

같은 상태 파일을 여러 사람이 쓴다. 다른 사람이 적용해 둔 계층에 `terraform destroy`나 다른 브랜치의 `apply`를 실행하면 서비스가 내려간다. 실행 전에 팀장에게 알린다.
