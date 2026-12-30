#!/usr/bin/env bash
# AWS CLI credential_process: VM 관리 ID 토큰 → AWS IAM 역할 임시 자격 증명
#   ~/.aws/config 의 [default] 에 credential_process = /opt/dr-cp/aws-web-identity.sh 로 연결한다(dr-cp-setup.sh 가 한다)
#   장기 액세스 키를 두지 않는다. 토큰은 VM 안 메타데이터 주소(169.254.169.254)에서만 받는다
#   STS 는 us-east-1 에서 부른다. 서울 STS 를 쓰면 서울 리전 장애 때 자격 증명 자체를 못 받는다
set -euo pipefail

[ -f "$HOME/.dr-cp.env" ] && . "$HOME/.dr-cp.env"
: "${AZURE_CLIENT_ID:?~/.dr-cp.env 의 AZURE_CLIENT_ID}"
: "${AWS_ROLE_ARN:?~/.dr-cp.env 의 AWS_ROLE_ARN (AWS 담당이 만든 역할)}"
AUD="${AWS_WEB_IDENTITY_AUDIENCE:-api://AzureADTokenExchange}"

token=$(curl -sf -H Metadata:true --max-time 5 \
  "http://169.254.169.254/metadata/identity/oauth2/token?api-version=2018-02-01&resource=$(python3 -c 'import sys,urllib.parse;print(urllib.parse.quote(sys.argv[1],safe=""))' "$AUD")&client_id=$AZURE_CLIENT_ID" \
  | python3 -c 'import sys,json;print(json.load(sys.stdin)["access_token"])') || { echo "관리 ID 토큰을 받지 못했다" >&2; exit 1; }

# 이 스크립트가 다시 불리지 않게 설정 파일 없이 부른다(AssumeRoleWithWebIdentity 는 서명이 필요 없다)
AWS_CONFIG_FILE=/dev/null AWS_SHARED_CREDENTIALS_FILE=/dev/null \
aws sts assume-role-with-web-identity --region us-east-1 --endpoint-url https://sts.us-east-1.amazonaws.com \
  --role-arn "$AWS_ROLE_ARN" --role-session-name "dr-cp-$(hostname)" --web-identity-token "$token" \
  --duration-seconds 3600 --output json \
| python3 -c 'import sys,json
c=json.load(sys.stdin)["Credentials"]
print(json.dumps({"Version":1,"AccessKeyId":c["AccessKeyId"],"SecretAccessKey":c["SecretAccessKey"],"SessionToken":c["SessionToken"],"Expiration":c["Expiration"]}))'
