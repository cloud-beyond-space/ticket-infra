#!/usr/bin/env bash
# AWS(EKS)에 앱을 올린다. 저장소 루트에서 실행한다.
#   bash deploy/aws/apply.sh <이미지 태그> [앱 저장소의 브랜치나 전체 커밋 해시]
#   예: bash deploy/aws/apply.sh 7eb2752 main
# 이미지 태그와 매니페스트는 같은 커밋이어야 한다. main이 그 커밋보다 앞서 있으면 전체 해시를 넣는다
# 먼저 있어야 하는 것: aws/00~35 계층 apply, 50-edge의 인증서, 그 커밋으로 빌드한 이미지(build-push.sh),
# 클러스터 관리자 권한(30-compute의 admin_users)과 kubectl 연결
set -euo pipefail
TAG=${1:?이미지 태그(앱 저장소의 짧은 커밋 해시)를 넣는다}
REF=${2:-main}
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
