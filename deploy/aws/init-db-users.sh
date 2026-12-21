#!/usr/bin/env bash
# RDS에 앱 계정 두 개를 만든다. RDS는 VPC 밖에서 접속할 수 없어 클러스터 안의 임시 Pod에서 실행한다.
#   ticketing     : 스키마 소유자 (migrate Job)
#   ticketing_app : SELECT, INSERT, UPDATE만 (backend)
# 비밀번호는 Secrets Manager에서 읽어 임시 Secret으로만 넘기고, 끝나면 Pod와 Secret을 지운다. 화면에 출력하지 않는다
set -euo pipefail
tf() { terraform -chdir="aws/$1" output -json "$2"; }
RDS=$(tf 20-data db | python -c "import sys,json; print(json.load(sys.stdin)['main']['address'])")
MASTER_ARN=$(tf 20-data db | python -c "import sys,json; print(json.load(sys.stdin)['main']['master_user_secret_arn'])")

cleanup() { kubectl delete pod rds-init -n ticketing --ignore-not-found --now > /dev/null 2>&1; kubectl delete secret rds-init -n ticketing --ignore-not-found > /dev/null 2>&1; }
trap cleanup EXIT
cleanup

# 값은 변수에만 담는다. set -x 를 켜지 않는다
MASTER=$(aws secretsmanager get-secret-value --secret-id "$MASTER_ARN" --query SecretString --output text | python -c "import sys,json; print(json.load(sys.stdin)['password'])")
APP=$(aws secretsmanager get-secret-value --secret-id ticketing/eks/backend --query SecretString --output text)
OWNER_PW=$(printf '%s' "$APP" | python -c "import sys,json; print(json.load(sys.stdin)['DB_OWNER_PASSWORD'])")
APP_PW=$(printf '%s' "$APP" | python -c "import sys,json; print(json.load(sys.stdin)['DB_APP_PASSWORD'])")

SQL="CREATE USER IF NOT EXISTS 'ticketing'@'%' IDENTIFIED BY '${OWNER_PW}';
GRANT ALL PRIVILEGES ON ticketing.* TO 'ticketing'@'%';
CREATE USER IF NOT EXISTS 'ticketing_app'@'%' IDENTIFIED BY '${APP_PW}';
GRANT SELECT, INSERT, UPDATE ON ticketing.* TO 'ticketing_app'@'%';
SELECT user, host FROM mysql.user WHERE user LIKE 'ticketing%';"

kubectl create secret generic rds-init -n ticketing --from-literal=master="$MASTER" --from-literal=sql="$SQL" > /dev/null
kubectl run rds-init -n ticketing --restart=Never --image=mysql:8.4 --overrides='{"spec":{"containers":[{"name":"rds-init","image":"mysql:8.4","command":["sh","-c","mysql -h '"$RDS"' -uadmin -p\"$MASTER\" --ssl-mode=REQUIRED -t -e \"$SQL\" 2>/dev/null"],"env":[{"name":"MASTER","valueFrom":{"secretKeyRef":{"name":"rds-init","key":"master"}}},{"name":"SQL","valueFrom":{"secretKeyRef":{"name":"rds-init","key":"sql"}}}]}]}}' > /dev/null
kubectl wait -n ticketing --for=jsonpath='{.status.phase}'=Succeeded pod/rds-init --timeout=180s > /dev/null
kubectl logs -n ticketing rds-init
