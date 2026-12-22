#!/usr/bin/env bash
# 앱 저장소의 한 커밋을 빌드해 ECR에 올린다. 앱 저장소(Ticket)의 루트에서 실행한다.
#   bash <이 저장소>/deploy/aws/build-push.sh
# CI(GitHub Actions)가 생기기 전까지 손으로 쓰는 임시 절차다
set -euo pipefail
TAG=$(git rev-parse --short HEAD)
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
REG=$ACCOUNT.dkr.ecr.ap-northeast-2.amazonaws.com
aws ecr get-login-password --region ap-northeast-2 | docker login --username AWS --password-stdin "$REG" > /dev/null
for c in backend frontend; do
  docker build --platform linux/amd64 --build-arg APP_VERSION="$TAG" --build-arg APP_COMMIT="$TAG" \
    -t "$REG/overtheuniverse-ticketservice-ecr-$c:$TAG" "$c"
  docker push "$REG/overtheuniverse-ticketservice-ecr-$c:$TAG"
done
echo "pushed tag: $TAG"
