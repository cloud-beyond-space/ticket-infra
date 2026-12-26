#!/usr/bin/env bash
# RDS에 접속할 도구 Pod(EKS). Azure 쪽 mysql-toolbox(azure/core/modules/data/scripts/mysql-toolbox.yaml)와 같은 역할이다
# RDS는 VPC 안 사설 주소만 있어서, PC에서는 이 Pod를 거쳐 mysql · mysqldump 를 실행한다
#
#   ./dr/rds/rds-toolbox.sh up       Pod를 띄운다 (관리자 비밀번호를 임시 Secret으로 넣는다)
#   ./dr/rds/rds-toolbox.sh status   Pod 상태와 접속 확인 (SELECT 버전 · read_only · gtid_executed)
#   ./dr/rds/rds-toolbox.sh sql      표준 입력의 SQL을 실행한다   예) echo 'SHOW REPLICA STATUS\G' | ./dr/rds/rds-toolbox.sh sql
#   ./dr/rds/rds-toolbox.sh down     Pod와 Secret을 지운다 (작업이 끝나면 반드시)
#
# 비밀번호
#   - RDS 관리자(admin) 비밀번호는 RDS가 관리하는 Secrets Manager 값(20-data output db.main.master_user_secret_arn)에서 읽는다
#   - 화면 · 명령 인자 · 파일에 남기지 않는다. 표준 입력으로 임시 Secret(rds-toolbox)을 만들고, Pod 안 ~/.my.cnf(600)로만 쓴다
#   - deploy/aws/init-replication.sh 의 임시 Pod(rds-repl)와 같은 방식이다. 작업이 끝나면 down 으로 지운다
#
# 입력(환경 변수). 비우면 terraform output 에서 읽는다(aws/20-data 가 init 되어 있어야 한다)
#   RDS_HOST          RDS 주소
#   MASTER_SECRET_ARN 관리자 비밀번호가 든 Secrets Manager ARN
#                     terraform output 을 못 읽으면 aws rds describe-db-instances(RDS_ID)로 찾는다
#   RDS_ID            RDS 인스턴스 이름. 기본 overtheuniverse-ticketservice-db-main
#   KCTX              kubectl 컨텍스트. 기본 dr-aws
#   NS                네임스페이스. 기본 ticketing
#
# 저장소 루트 어디서든 실행할 수 있다. macOS 기본 bash(3.2)에서도 동작한다
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
KCTX=${KCTX:-dr-aws}
NS=${NS:-ticketing}
RDS_ID=${RDS_ID:-overtheuniverse-ticketservice-db-main}
POD=rds-toolbox
k() { kubectl --context "$KCTX" -n "$NS" "$@"; }
die() { echo "오류: $*" >&2; exit 1; }
for c in kubectl aws python3; do command -v "$c" >/dev/null 2>&1 || die "$c 명령이 없다"; done

tf_db() { (cd "$ROOT/aws/20-data" && terraform output -json db 2>/dev/null) | python3 -c "import sys,json; print(json.load(sys.stdin)['main']['$1'])" 2>/dev/null || true; }

up() {
  RDS_HOST=${RDS_HOST:-$(tf_db address)}
  MASTER_SECRET_ARN=${MASTER_SECRET_ARN:-$(tf_db master_user_secret_arn)}
  # terraform output 을 못 읽으면 AWS API에서 직접 찾는다
  if [ -z "$RDS_HOST" ] || [ -z "$MASTER_SECRET_ARN" ]; then
    read -r h a < <(aws rds describe-db-instances --region "${AWS_REGION:-ap-northeast-2}" --db-instance-identifier "$RDS_ID" \
      --query 'DBInstances[0].[Endpoint.Address, MasterUserSecret.SecretArn]' --output text 2>/dev/null || true)
    RDS_HOST=${RDS_HOST:-$h}; MASTER_SECRET_ARN=${MASTER_SECRET_ARN:-$a}
  fi
  [ -n "$RDS_HOST" ] && [ "$RDS_HOST" != None ] || die "RDS_HOST 를 찾지 못했다 (aws 자격 증명 확인, 또는 RDS_HOST · MASTER_SECRET_ARN 지정)"
  [ -n "$MASTER_SECRET_ARN" ] || die "MASTER_SECRET_ARN 을 찾지 못했다"

  if k get pod "$POD" >/dev/null 2>&1; then echo "이미 있다: $POD"; status; return; fi

  # 비밀번호: Secrets Manager → 표준 입력 → Secret. 셸 변수 · 화면에 남기지 않는다
  aws secretsmanager get-secret-value --secret-id "$MASTER_SECRET_ARN" --query SecretString --output text |
    python3 -c 'import sys,json,base64
p = json.load(sys.stdin)["password"]
print(json.dumps({"apiVersion": "v1", "kind": "Secret", "type": "Opaque",
                  "metadata": {"name": sys.argv[1], "labels": {"app": sys.argv[1]}},
                  "data": {"password": base64.b64encode(p.encode()).decode()}}))' "$POD" |
    k apply -f - >/dev/null   # --from-file=password=/dev/stdin 은 윈도우 kubectl 에서 읽지 못한다. Secret 매니페스트를 표준 입력으로 넘긴다

  cat <<YAML | k apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: $POD
  namespace: $NS
  labels: { app: $POD }
spec:
  restartPolicy: Never
  containers:
  - name: mysql
    image: mysql:8.4
    # 시작할 때 ~/.my.cnf(600)를 만들고 기다린다. 이후 kubectl exec 의 mysql 은 이 파일로 접속한다
    command: ["sh", "-c"]
    args:
    - |
      umask 077
      p=\$(cat /secret/password); p=\$(printf '%s' "\$p" | sed 's/\\\\/\\\\\\\\/g; s/"/\\\\"/g')
      printf '[client]\nhost=%s\nport=3306\nuser=admin\npassword="%s"\nssl-mode=REQUIRED\nconnect-timeout=10\n' "\$RDS_HOST" "\$p" > /root/.my.cnf
      printf '[mysqldump]\nhost=%s\nuser=admin\npassword="%s"\nssl-mode=REQUIRED\n' "\$RDS_HOST" "\$p" >> /root/.my.cnf
      unset p
      exec sleep infinity
    env:
    - { name: RDS_HOST, value: "$RDS_HOST" }
    resources:
      requests: { cpu: 50m, memory: 128Mi }
      limits: { memory: 1Gi }
    volumeMounts:
    - { name: secret, mountPath: /secret, readOnly: true }
    - { name: work, mountPath: /work }
  volumes:
  - name: secret
    secret: { secretName: $POD, defaultMode: 0400 }
  - name: work
    emptyDir: {}
YAML
  k wait --for=condition=Ready "pod/$POD" --timeout=120s >/dev/null || die "Pod가 Ready가 되지 않았다 (kubectl --context $KCTX -n $NS describe pod $POD)"
  status
}

status() {
  k get pod "$POD" -o wide 2>/dev/null || { echo "Pod 없음 (up 으로 띄운다)"; return 1; }
  echo "--- RDS"
  k exec -i "$POD" -- mysql -N -e "SELECT CONCAT('version: ', @@version), CONCAT('read_only: ', @@global.read_only), CONCAT('lower_case_table_names: ', @@lower_case_table_names), CONCAT('gtid_mode: ', @@global.gtid_mode); SELECT CONCAT('gtid_executed: ', @@global.gtid_executed);" 2>&1 | tr '\t' '\n'
}

sql() { k exec -i "$POD" -- mysql "$@"; }

down() {
  k delete pod "$POD" --ignore-not-found --now >/dev/null
  k delete secret "$POD" --ignore-not-found >/dev/null
  echo "지움: pod/$POD, secret/$POD"
}

case "${1:-}" in
  up) up ;;
  status) status ;;
  sql) shift; sql "$@" ;;
  down) down ;;
  *) sed -n '2,8p' "$0"; exit 2 ;;
esac
