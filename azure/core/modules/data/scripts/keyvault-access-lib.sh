#!/usr/bin/env bash
# Key Vault 비밀을 PC에서 읽고 쓸 때 쓰는 함수(직접 실행하지 않고 source 한다)
#
# Key Vault 는 허용 IP 목록(network_acls.ip_rules)에 없는 곳의 접속을 거부한다. 이 목록은 terraform 이 관리하지 않는다
# (azure/core/modules/data/main-keyvault.tf 의 ignore_changes). 그래서 kv_secret 이 실행할 때마다 스스로 처리한다
#   1) 이 PC의 공용 IP를 알아낸다
#   2) 허용 IP 목록에 없으면 넣고, 읽힐 때까지 기다린다(실측 약 3초, 최대 90초)
#   3) az keyvault secret <인자> 를 실행한다
#   4) 2)에서 넣었으면 다시 뺀다(실패 · Ctrl-C 로 끝나도 뺀다). 원래 목록에 있던 IP는 건드리지 않는다
#
# 쓰는 법: az keyvault secret show --vault-name X ...  →  kv_secret show --vault-name X ...
# 필요 권한: 허용 IP 목록을 바꾸는 권한(Microsoft.KeyVault/vaults/write. Contributor 에 들어 있다)과 비밀 역할
# 같은 PC에서 두 스크립트를 동시에 돌리면 먼저 끝난 쪽이 IP를 빼서 다른 쪽 읽기가 실패할 수 있다
kv_secret() {
  local vault="" prev="" a
  for a in "$@"; do
    [ "$prev" != --vault-name ] || vault=$a
    case "$a" in --vault-name=*) vault=${a#*=} ;; esac
    prev=$a
  done
  [ -n "$vault" ] || { echo "오류: kv_secret 에 --vault-name 이 없다" >&2; return 1; }

  # 서브셸: EXIT trap 이 부르는 스크립트의 trap 과 섞이지 않는다. 표준 입력은 쓰지 않는다(부르는 쪽 입력을 먹지 않게)
  (
    set +e
    ip=$(curl -4 -s --max-time 15 https://ifconfig.me | tr -d '[:space:]')
    printf '%s' "$ip" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$' \
      || { echo "오류: 이 PC의 공용 IPv4 를 알아내지 못했다(Key Vault $vault 허용 IP 목록에 넣을 주소)" >&2; exit 1; }

    if ! az keyvault network-rule list -n "$vault" --query 'ipRules[].value' -o tsv 2>/dev/null \
      | tr -d '\r' | grep -Eqx "${ip//./\\.}(/32)?"; then
      az keyvault network-rule add -n "$vault" --ip-address "$ip/32" -o none --only-show-errors >&2 \
        || { echo "오류: Key Vault $vault 허용 IP 목록에 $ip 를 넣지 못했다(목록을 바꾸는 권한 확인)" >&2; exit 1; }
      trap 'az keyvault network-rule remove -n "$vault" --ip-address "$ip/32" -o none --only-show-errors >&2 \
        || echo "경고: Key Vault 허용 IP 목록에서 $ip 를 빼지 못했다. 직접: az keyvault network-rule remove -n $vault --ip-address $ip/32" >&2' EXIT
      end=$(( $(date +%s) + 90 ))
      until az keyvault secret list --vault-name "$vault" --maxresults 1 -o none 2>/dev/null; do
        [ "$(date +%s)" -lt "$end" ] \
          || { echo "오류: IP $ip 를 넣고 90초가 지나도 Key Vault $vault 를 읽지 못한다(비밀 역할 확인)" >&2; exit 1; }
        sleep 3
      done
    fi

    az keyvault secret "$@"
  ) < /dev/null
}
