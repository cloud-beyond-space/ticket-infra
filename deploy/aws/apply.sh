#!/usr/bin/env bash
# AWS(EKS)에 앱을 올린다. 저장소 루트에서 실행한다.
#   bash deploy/aws/apply.sh [이미지 태그] [앱 저장소의 브랜치나 전체 커밋 해시]
#   예: bash deploy/aws/apply.sh                  ECR 의 최신 태그와 그 커밋의 매니페스트 (GitHub Actions 가 이렇게 부른다)
#       bash deploy/aws/apply.sh 7eb2752 main     태그와 매니페스트를 직접 고른다
#       bash deploy/aws/apply.sh --latest-tag     배포하지 않고 고를 태그만 출력한다
# 태그를 생략하면 ECR 의 backend, frontend 저장소 둘 다에 있는 태그(커밋 해시 7자리) 중 가장 늦게 올라온 것을 쓰고,
# 매니페스트도 그 커밋으로 맞춘다. 태그를 넣으면 두 번째 값의 기본은 main 이다
# 이미지 태그와 매니페스트는 같은 커밋이어야 한다. main이 그 커밋보다 앞서 있으면 전체 해시를 넣는다
# 먼저 있어야 하는 것: aws/00~35 계층 apply, 50-edge의 인증서, 그 커밋으로 빌드한 이미지(앱 저장소의 빌드 워크플로나 build-push.sh),
# 클러스터 관리자 권한(30-compute의 admin_users)과 kubectl 연결
# 종료 코드: 0 성공, 3 두 저장소에 공통으로 있는 이미지 태그가 없음(아직 빌드 전), 그 밖의 값은 실패
set -euo pipefail
NO_IMAGE=3
REGION=ap-northeast-2
ECR_PREFIX=overtheuniverse-ticketservice-ecr # aws/shared 의 저장소 이름 규칙: {이 값}-{backend|frontend}
APP_REPO=cloud-beyond-space/Ticket

# 태그가 붙은 이미지의 올라온 시각과 태그 목록. aws 오류(권한, 저장소 없음, 요청 제한)는 "이미지 없음"으로 보지 않고 그대로 실패한다
ecr_images() {
  aws ecr describe-images --region "$REGION" --repository-name "$ECR_PREFIX-$1" \
    --filter tagStatus=TAGGED --query 'imageDetails[].[imagePushedAt,imageTags]' --output json
}

# 두 저장소 모두에 있는 태그 중 가장 늦게 올라온 것. 없으면 아무것도 출력하지 않는다
# 태그 하나의 시각은 두 저장소 중 늦은 쪽(둘 다 갖춰진 때)으로 본다. 커밋 해시 7자리가 아닌 태그는 매니페스트 커밋을 알 수 없어 뺀다
latest_common_tag() {
  local backend frontend
  backend=$(ecr_images backend) || return 1 # 명령 치환 안에서는 set -e 가 꺼지므로 직접 멈춘다
  frontend=$(ecr_images frontend) || return 1
  BACKEND=$backend FRONTEND=$frontend python -c '
import datetime, json, os, re

def pushed(images):
    out = {}
    for at, tags in images or []:
        at = datetime.datetime.fromisoformat(at)
        for tag in tags or []:
            if re.fullmatch("[0-9a-f]{7}", tag) and (tag not in out or at > out[tag]):
                out[tag] = at
    return out

b = pushed(json.loads(os.environ["BACKEND"]))
f = pushed(json.loads(os.environ["FRONTEND"]))
common = {tag: max(b[tag], f[tag]) for tag in b if tag in f}
if common:
    print(max(common, key=lambda tag: (common[tag], tag)))
'
}

# 짧은 해시를 전체 해시로 바꾼다. kustomize 는 원격 주소의 ref 에 짧은 해시를 받지 못한다
full_commit() {
  local auth=()
  [ -z "${GH_TOKEN:-${GITHUB_TOKEN:-}}" ] || auth=(-H "Authorization: Bearer ${GH_TOKEN:-$GITHUB_TOKEN}")
  curl -fsS ${auth[@]+"${auth[@]}"} -H "Accept: application/vnd.github.sha" "https://api.github.com/repos/$APP_REPO/commits/$1"
}

TAG_ONLY=false
if [ "${1:-}" = "--latest-tag" ]; then TAG_ONLY=true; shift; fi

TAG=${1:-}
if [ -n "$TAG" ]; then
  REF=${2:-main}
else
  TAG=$(latest_common_tag)
  if [ -z "$TAG" ]; then
    echo "ECR 의 backend, frontend 저장소에 공통으로 있는 이미지 태그가 없다. 앱 저장소가 이미지를 올린 뒤 다시 실행한다" >&2
    exit "$NO_IMAGE"
  fi
  REF=${2:-}
fi
if [ "$TAG_ONLY" = true ]; then echo "$TAG"; exit 0; fi
if [ -z "$REF" ]; then
  REF=$(full_commit "$TAG")
  [[ "$REF" =~ ^[0-9a-f]{40}$ ]] || { echo "앱 저장소에서 커밋 $TAG 의 전체 해시를 찾지 못했다" >&2; exit 1; }
fi
echo "이미지 태그: $TAG, 매니페스트: $REF"

tf() { terraform -chdir="aws/$1" output -json "$2"; }
pick() { python -c "import sys,json; d=json.load(sys.stdin); print(d$1)"; }

RDS=$(tf 20-data db | pick "['main']['address']")
REDIS=$(tf 20-data redis | pick "['app']['primary_endpoint_address']")
ECR_B=$(tf 30-compute ecr | pick "['backend']['repository_url']")
ECR_F=$(tf 30-compute ecr | pick "['frontend']['repository_url']")
CERT=$(tf 50-edge acm | pick "['origin']['arn']")

# DB 계정이 없으면 migrate Job이 접속하지 못한다. 먼저 만든다 (이미 있으면 그대로 둔다)
kubectl create namespace ticketing --dry-run=client -o yaml | kubectl apply -f - > /dev/null
bash deploy/aws/init-db-users.sh

# Job은 수정할 수 없다. 다시 돌리려면 지우고 만든다
kubectl delete job migrate -n ticketing --ignore-not-found > /dev/null

# kustomize는 원격 주소 안의 자리표시를 바꿔 주지 않는다. 임시 폴더에 복사해 먼저 채운다
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
cp deploy/aws/*.yaml "$WORK/"
sed -i "s|APP_REF|$REF|; s|IMAGE_TAG|$TAG|g; s|ECR_BACKEND|$ECR_B|; s|ECR_FRONTEND|$ECR_F|; s|RDS_ADDRESS|$RDS|; s|REDIS_ADDRESS|$REDIS|; s|CERT_ARN|$CERT|" "$WORK/kustomization.yaml"
kubectl kustomize "$WORK" | kubectl apply -f -

kubectl wait --for=condition=complete job/migrate -n ticketing --timeout=300s
kubectl rollout status deploy/backend -n ticketing --timeout=300s
kubectl rollout status deploy/frontend -n ticketing --timeout=300s
kubectl get ingress ticketing -n ticketing
