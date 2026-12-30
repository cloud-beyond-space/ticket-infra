# CI/CD 할 일

2026-12-24 기준. AWS(EKS)는 운영, Azure(AKS)는 warm standby(평소 backend 0개)다.

## 완성되면 이렇게 돌아간다

```
앱 코드 병합 (Ticket)
  → 이미지 빌드 → ECR + ACR에 같은 태그로 push
  → 배포 파일의 이미지 태그 변경
  → EKS · AKS의 Argo CD가 각자 배포

인프라 코드 PR (ticket-infra)  → AWS · Azure plan을 PR 댓글로 표시
인프라 코드 병합               → AWS 배포 → Azure dev 배포 (클러스터를 배포하면 Argo CD 설치까지)
```

## 1단계. 이미지 올리기

- [x] 이미지 빌드 워크플로 작성, `Ticket` PR #3 올림
- [x] GitHub 로그인 허용 값에 저장소 ID 추가, `ticket-infra` PR #6 병합
- [ ] `azure/global`에 `terraform apply` (나)
- [ ] `aws/00-iam`에 `terraform apply` (AWS 담당)
- [ ] `Ticket` PR #3 승인받기 (@LEEHS01)
- [ ] 위 세 개가 끝나면 PR #3 병합
- [ ] ECR과 ACR에 같은 태그가 올라왔는지 확인

> PR #3은 두 `apply`보다 먼저 병합하지 않는다. 로그인에서 실패할 수 있다.

## 2단계. 인프라 자동 배포

**나**
- [x] GitHub Actions 계정이 Azure 관리자 목록에 있는지 확인
- [ ] DR팀에서 `azure/core`의 실제 `terraform.tfvars`, `env.dev.tfvars` 내용 받기
- [x] `azure/core/env.dev.tfvars`는 git에 올린다. git에 올리지 않는 값은 `ticket-infra`의 Secret `TF_VAR_INFRA_VPN_SHARED_KEYS`로 등록. AKS · Key Vault 관리자 목록은 `azure/global/terraform.tfvars`의 `admin_object_ids`에 넣고 PC에서 `global`을 apply한다(Secret `TF_VAR_INFRA_AKS_ADMIN_OBJECT_IDS`는 이제 쓰지 않는다) (Variables `TFVARS_COMMON`, `TFVARS_DEV`는 쓰지 않는다)
- [ ] 워크플로를 `ticket-infra`에 PR로 올리기 (아래 "파일 위치")
- [ ] Azure 코드만 바꾼 PR로 plan 댓글이 달리는지 시험. 삭제 · 교체가 없는지 확인

**AWS 담당**
- [ ] `ticket-infra`용 역할 2개: plan(조회), apply(변경)
- [ ] 두 역할의 EKS 접근 권한. Argo CD와 로드밸런서 컨트롤러 설치에 필요하다
- [ ] Secrets 등록: `AWS_PLAN_ROLE_ARN`, `AWS_APPLY_ROLE_ARN`, `TFVARS_AWS_15_VPN`, `TFVARS_AWS_50_EDGE`, `TFVARS_AWS_60_SYNC`
- [ ] `aws/36-argocd`(EKS용 Argo CD 설치 코드) 검토

**같이 정할 것**
- [ ] 배포 전 승인자를 둘지. 두려면 저장소 관리자가 `dev` environment에 지정한다
- [ ] plan 댓글과 로그가 공개돼도 되는지. 저장소가 공개라 계정 ID, IP, 알림 이메일이 보일 수 있다

> Azure dev는 실제 DR 환경이다. 병합하면 바로 적용되므로 DR팀에 먼저 알린다.

## 3단계. 앱 자동 배포

**AKS**
- [x] 배포 파일 작성 (`~/Ticket-aks`, 브랜치 `feat/aks-overlay`)
- [ ] DR팀과 아래 "DR팀과 정할 것" 합의
- [ ] `feat/aks-overlay` 브랜치를 `Ticket`에 PR로 올리기
- [ ] Argo CD가 `Synced`인지, frontend 2개 · backend 0개인지 확인

**EKS**
- [x] Argo CD 설치 코드 작성, 배포 워크플로에 연결
- [ ] EKS용 배포 파일 만들기. 지금은 `deploy/aws/apply.sh`가 하는 일이다
- [ ] Argo CD에 EKS 앱 연결
- [ ] `apply.sh` 사용 중단. 둘을 같이 쓰면 서로 덮어쓴다

**공통**
- [ ] `apps.build.yml`에 이미지 태그를 배포 파일에 적는 단계 추가

> EKS용 Argo CD 파일은 `k8s/argocd`에 넣지 않는다. AKS가 그 폴더를 통째로 읽어 AKS에도 배포된다.

## DR팀과 정할 것 (JJY, HSM)

- [ ] AWS로 복귀할 때 AKS backend를 직접 0개로 내리는 단계 추가. Argo CD는 개수를 줄이지 않는다. 빠지면 복제가 깨질 수 있다
- [ ] `failback.sh` 실행 전에 Argo CD를 대기용으로 바꾸기. 안 바꾸면 내린 backend를 다시 올린다
- [ ] `pilot.sh up`과 Argo CD 중 하나로 AKS 앱 배포를 통일
- [ ] 자동 전환 함수를 쓸지. 지금은 꺼져 있고, 켜려면 코드 수정이 필요하다 (DB 읽기 전용 해제, backend 개수, AWS 경보 연결)

## 파일 위치

지금은 모두 로컬에만 있다.

| 로컬 | 올릴 저장소 | 올릴 위치 |
|---|---|---|
| `workflows/apps.build.yml` | `Ticket` | PR #3에 이미 있음 |
| `workflows/infra.*.yml` (6개) | `ticket-infra` | `.github/workflows/` |
| `workflows/scripts/*` (4개) | `ticket-infra` | `.github/scripts/` |
| `aws/36-argocd/` | `ticket-infra` | 그대로 |
| `~/Ticket-aks` (브랜치 `feat/aks-overlay`) | `Ticket` | 그대로 |

`aws/36-argocd`는 AWS 역할과 Secrets가 준비된 뒤에 올린다. 먼저 병합하면 AWS 배포가 로그인에서 실패한다.
