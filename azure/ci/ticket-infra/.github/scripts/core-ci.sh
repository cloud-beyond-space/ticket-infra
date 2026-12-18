#!/usr/bin/env bash
# infra/core review · deploy 워크플로가 같이 쓰는 스크립트
#   core-ci.sh tfvars    {env}   저장소 변수(TFVARS_COMMON · TFVARS_ENV) → terraform.tfvars · env.{env}.tfvars
#   core-ci.sh runner-ip         러너 공용 IP를 찾아 RUNNER_IP · KV_ALLOWED_IPS 를 다음 스텝에 넘긴다
#   core-ci.sh kv-open   {env}   Key Vault 방화벽에 러너 IP를 넣는다(plan의 refresh가 비밀을 읽는다)
#   core-ci.sh kv-close  {env}   넣은 러너 IP를 뺀다
set -euo pipefail

cmd="${1:?사용법: core-ci.sh tfvars|runner-ip|kv-open|kv-close [env]}"
env_name="${2:-}"

# core/locals.tf 의 namespace · resource_group 규칙과 같다
rg="OverTheUniverse-TicketService-${env_name}-rg-core"

# Key Vault 이름에는 임의 접미사가 붙으므로 Resource Group에서 찾는다. 없으면(첫 배포) 빈 값
key_vault_name() {
  az keyvault list --resource-group "$rg" --query '[0].name' --output tsv 2>/dev/null || true
}

case "$cmd" in
  tfvars)
    : "${env_name:?env가 필요하다}"

    # 변수가 있으면 파일을 만든다. 없으면 저장소에 올라온 파일을 쓴다(tfvars를 커밋하는 방식으로 바꿨을 때)
    write() {
      local file="$1" content="$2" var_name="$3"

      if [ -n "$content" ]; then
        printf '%s\n' "$content" > "$file"
      elif [ ! -f "$file" ]; then
        echo "::error::${file} 이 없다. 저장소 변수 ${var_name} 를 등록한다 (Settings → Secrets and variables → Actions → Variables)"
        exit 1
      fi
    }

    write "terraform.tfvars" "${TFVARS_COMMON:-}" "TFVARS_COMMON"
    write "env.${env_name}.tfvars" "${TFVARS_ENV:-}" "TFVARS_${env_name^^}"
    ;;

  runner-ip)
    # 러너 IP는 실행할 때마다 바뀐다. 파일 · 변수에 고정해서 적지 않는다
    ip="$(curl -fsS --max-time 10 https://api.ipify.org || curl -fsS --max-time 10 https://checkip.amazonaws.com)"
    ip="${ip//[[:space:]]/}"

    if [[ ! "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
      echo "::error::러너 공용 IP를 찾지 못했다"
      exit 1
    fi

    # 사람 PC처럼 계속 허용할 IP(저장소 변수 KEY_VAULT_ALLOWED_IPS, JSON 배열)에 러너 IP를 더한다
    # -var 는 tfvars의 data_key_vault_allowed_ips 를 통째로 덮어쓴다
    ips="$(jq -cn --arg ip "$ip" --argjson extra "${KEY_VAULT_ALLOWED_IPS:-[]}" '$extra + [$ip] | unique')"

    {
      echo "RUNNER_IP=${ip}"
      echo "KV_ALLOWED_IPS=${ips}"
    } >> "$GITHUB_ENV"
    ;;

  kv-open)
    : "${env_name:?env가 필요하다}"
    : "${RUNNER_IP:?runner-ip를 먼저 실행한다}"

    kv="$(key_vault_name)"
    if [ -z "$kv" ]; then
      echo "Key Vault가 아직 없다(첫 배포). 건너뛴다"
      exit 0
    fi

    az keyvault network-rule add --name "$kv" --ip-address "$RUNNER_IP" --output none

    # 방화벽 규칙이 적용될 때까지 기다린다. 비밀 목록이 읽히면 끝
    for _ in $(seq 1 18); do
      if az keyvault secret list --vault-name "$kv" --maxresults 1 --output none 2>/dev/null; then
        exit 0
      fi
      sleep 10
    done

    # 3분이 지나도 안 읽히면 IP가 아니라 권한 문제일 수 있다(CI 주체가 infra_aks_admin_object_ids 에 없음)
    echo "::warning::Key Vault ${kv} 의 비밀 목록을 읽지 못했다. 방화벽 적용 지연 또는 CI 주체의 Key Vault 역할을 확인한다"
    ;;

  kv-close)
    : "${env_name:?env가 필요하다}"

    kv="$(key_vault_name)"
    if [ -z "$kv" ] || [ -z "${RUNNER_IP:-}" ]; then
      exit 0
    fi

    # 실패해도 잡을 실패로 만들지 않는다. 남은 IP는 다음 실행의 apply가 정리한다
    az keyvault network-rule remove --name "$kv" --ip-address "$RUNNER_IP" --output none \
      || echo "::warning::Key Vault ${kv} 방화벽에서 러너 IP를 빼지 못했다"
    ;;

  *)
    echo "::error::알 수 없는 명령: ${cmd}"
    exit 1
    ;;
esac
