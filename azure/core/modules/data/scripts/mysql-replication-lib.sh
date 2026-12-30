#!/usr/bin/env bash
# mysql-replication-*.sh 가 함께 쓰는 함수(직접 실행하지 않고 source 한다)
# Azure MySQL에 관리자 계정으로 접속하는 부분만 맡는다. 비밀번호는 화면 · 명령줄 인자에 남기지 않는다
#
# 공통 입력(환경 변수)
#   RG              리소스 그룹 이름                                   (필수)
#   SERVER          MySQL Flexible Server 이름                         (필수)
#   ADMIN_USER      관리자 계정. 기본 mysqladmin
#   ADMIN_PASSWORD  관리자 비밀번호. 없으면 KEY_VAULT 에서 읽는다
#   KEY_VAULT       Key Vault 이름. ADMIN_PASSWORD 가 없을 때 필수
#                   (비밀 이름은 ADMIN_PASSWORD_SECRET, 기본 mysql-admin-password)
#   HOST            접속 주소. 기본은 az 로 조회한 서버 FQDN
#   YES=1           확인 질문을 건너뛴다
#   KUBE_POD        값이 있으면 이 PC의 mysql 대신 AKS 안의 Pod(mysql-toolbox.yaml)에서 mysql을 실행한다
#                   관리자 비밀번호는 Pod에 마운트된 Key Vault 비밀을 쓴다(ADMIN_PASSWORD · KEY_VAULT 불필요)
#   KUBE_NAMESPACE  KUBE_POD 의 네임스페이스. 기본 ticketing
#
# 실행 위치: 서버는 VNet 안 사설 IP만 있다(공용 접근 없음). VNet 안의 호스트나 VPN으로 이어진 PC에서 실행한다
#   둘 다 아니면 KUBE_POD=mysql-toolbox 로 AKS 안의 Pod를 거친다(kubectl 로 클러스터에 접속할 수 있어야 한다)
#   사설 DNS(*.private.mysql.database.azure.com)를 풀 수 없으면 HOST 에 사설 IP를 넣는다
#   Key Vault 에서 비밀번호를 읽을 때는 kv_secret 이 이 PC의 IP를 허용 IP 목록에 넣었다가 뺀다(keyvault-access-lib.sh)

# $(…) 안에서도 set -e 가 살아 있게 한다(bash 4.4+)
shopt -s inherit_errexit

# kv_secret: Key Vault 허용 IP 목록에 이 PC의 IP를 넣고 → az keyvault secret 실행 → 뺀다
source "$(dirname "${BASH_SOURCE[0]}")/keyvault-access-lib.sh"

die() {
  echo "오류: $*" >&2
  exit 1
}

require_env() {
  local name
  for name in "$@"; do
    [ -n "${!name:-}" ] || die "환경 변수 $name 이(가) 필요하다"
  done
}

require_cmd() {
  local name
  for name in "$@"; do
    command -v "$name" >/dev/null 2>&1 || die "$name 명령이 없다"
  done
}

confirm() {
  [ "${YES:-}" = "1" ] && return 0

  local answer
  read -r -p "$1 계속하려면 yes 입력: " answer
  [ "$answer" = "yes" ] || die "취소했다"
}

# SQL 문자열 리터럴 안에 넣을 값의 \ 와 ' 를 이스케이프한다
sql_escape() {
  local value=$1
  value=${value//\\/\\\\}
  value=${value//\'/\\\'}
  printf '%s' "$value"
}

# 접속 정보를 임시 옵션 파일(600)에 쓴다. 비밀번호가 ps 출력 · 셸 기록에 남지 않게 하려는 것
MYSQL_CNF=""

# 실행마다 다른 이름을 쓴다(동시에 돌린 다른 스크립트가 끝나면서 이 파일을 지우지 않게)
KUBE_CNF=/tmp/mysql-admin.$$.cnf

kube_exec() {
  kubectl exec -i -n "${KUBE_NAMESPACE:-ticketing}" "$KUBE_POD" -- "$@"
}

cleanup() {
  [ -n "$MYSQL_CNF" ] && rm -f "$MYSQL_CNF"
  [ -n "${KUBE_POD:-}" ] && kube_exec rm -f "$KUBE_CNF" >/dev/null 2>&1
  return 0
}

# Pod 안에 옵션 파일을 만든다. 비밀번호는 Pod에 마운트된 파일에서 읽어 이 PC를 거치지 않는다
mysql_init_kube() {
  require_cmd az kubectl

  local host
  host=${HOST:-$(az mysql flexible-server show -g "$RG" -n "$SERVER" --query fullyQualifiedDomainName -o tsv)}
  [ -n "$host" ] || die "서버 주소를 찾지 못했다"

  trap cleanup EXIT
  kube_exec bash -c '
    set -euo pipefail
    umask 077
    p=$(cat "/mnt/secrets/$3")
    [ -n "$p" ] || { echo "관리자 비밀번호가 비어 있다" >&2; exit 1; }
    p=${p//\\/\\\\}
    p=${p//\"/\\\"}
    printf "[client]\nhost=%s\nport=3306\nuser=%s\npassword=\"%s\"\nssl-mode=REQUIRED\nconnect-timeout=10\n" "$1" "$2" "$p" > "$0"
  ' "$KUBE_CNF" "$host" "${ADMIN_USER:-mysqladmin}" "${ADMIN_PASSWORD_SECRET:-mysql-admin-password}"

  echo "접속: ${ADMIN_USER:-mysqladmin}@$host (Pod $KUBE_POD 경유)"
}

mysql_init() {
  require_env RG SERVER

  if [ -n "${KUBE_POD:-}" ]; then
    mysql_init_kube
    return 0
  fi

  require_cmd az mysql

  local host password
  host=${HOST:-$(az mysql flexible-server show -g "$RG" -n "$SERVER" --query fullyQualifiedDomainName -o tsv)}
  [ -n "$host" ] || die "서버 주소를 찾지 못했다"

  password=${ADMIN_PASSWORD:-}
  if [ -z "$password" ]; then
    require_env KEY_VAULT
    password=$(kv_secret show --vault-name "$KEY_VAULT" \
      --name "${ADMIN_PASSWORD_SECRET:-mysql-admin-password}" --query value -o tsv)
  fi
  [ -n "$password" ] || die "관리자 비밀번호가 비어 있다"

  password=${password//\\/\\\\}
  password=${password//\"/\\\"}

  trap cleanup EXIT
  umask 077
  MYSQL_CNF=$(mktemp)

  # Azure MySQL은 TLS 접속만 받는다(require_secure_transport = ON)
  cat >"$MYSQL_CNF" <<EOF
[client]
host=$host
port=3306
user=${ADMIN_USER:-mysqladmin}
password="$password"
ssl-mode=REQUIRED
connect-timeout=10
EOF

  echo "접속: ${ADMIN_USER:-mysqladmin}@$host"
}

# 표준 입력의 SQL을 실행한다(SQL을 인자로 넘기지 않는다)
mysql_run() {
  if [ -n "${KUBE_POD:-}" ]; then
    kube_exec mysql --defaults-extra-file="$KUBE_CNF" "$@"
  else
    mysql --defaults-extra-file="$MYSQL_CNF" "$@"
  fi
}

# SHOW REPLICA STATUS 에서 필요한 줄만 뽑는다. 복제 설정이 없으면 빈 문자열
# 접속 · 실행 오류는 삼키지 않는다(오류를 "복제 없음"으로 잘못 읽지 않게 조회와 걸러내기를 나눈다)
replica_status() {
  local raw
  raw=$(mysql_run --vertical <<<"SHOW REPLICA STATUS;") || return 1

  grep -E '^ *(Replica_IO_State|Source_Host|Source_User|Source_Port|Replica_IO_Running|Replica_SQL_Running|Seconds_Behind_Source|Auto_Position|Source_SSL_Allowed|Last_IO_Errno|Last_IO_Error|Last_SQL_Errno|Last_SQL_Error|Retrieved_Gtid_Set|Executed_Gtid_Set):' <<<"$raw" |
    sed -E 's/^ +//' || true
}

# 인자로 이미 조회한 결과를 주면 다시 조회하지 않는다
print_replica_status() {
  local status
  if [ "$#" -gt 0 ]; then
    status=$1
  else
    status=$(replica_status)
  fi

  echo "--- SHOW REPLICA STATUS"
  if [ -z "$status" ]; then
    echo "복제 설정 없음(원본이 지정되지 않았다)"
  else
    echo "$status"
  fi
}
