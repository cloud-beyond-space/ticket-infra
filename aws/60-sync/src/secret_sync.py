"""5-1. 비밀 값 AWS → Azure (Secrets Manager → Key Vault).

무한 반복 방지: 쓰기 전에 Key Vault의 현재 값과 비교해 같으면 쓰지 않는다.
Azure 쪽 함수가 AWS에 써서 이 함수가 다시 불려도, 값이 이미 같으므로 여기서 멈춘다.
"""
import json
import os
import re

import boto3

import azure_client

_secrets = boto3.client("secretsmanager")
_PREFIX = os.environ["SHARED_SECRET_PREFIX"]
_VAULT = f"https://{os.environ['KEY_VAULT_NAME']}.vault.azure.net"
_SCOPE = "https://vault.azure.net/.default"
_API = "api-version=7.4"


def _vault_name(secret_name):
    """Key Vault 이름에는 영문, 숫자, 하이픈만 쓸 수 있다. ticketing/shared/jwt → ticketing-shared-jwt"""
    return re.sub(r"[^0-9A-Za-z-]", "-", secret_name)


def _sync(secret_name):
    value = _secrets.get_secret_value(SecretId=secret_name).get("SecretString")
    if value is None:
        print(f"건너뜀(문자열 값이 아님): {secret_name}")
        return "skipped"

    url = f"{_VAULT}/secrets/{_vault_name(secret_name)}?{_API}"
    status, body, _ = azure_client.call("GET", url, _SCOPE, ok_missing=True)
    if status == 200 and json.loads(body).get("value") == value:
        print(f"변경 없음: {secret_name}")
        return "unchanged"

    payload = json.dumps({"value": value, "tags": {"synced-from": "aws"}}).encode()
    azure_client.call("PUT", url, _SCOPE, headers={"Content-Type": "application/json"}, data=payload)
    print(f"동기화함: {secret_name}")
    return "synced"


def _all_shared_secret_names():
    pages = _secrets.get_paginator("list_secrets").paginate(Filters=[{"Key": "name", "Values": [_PREFIX]}])
    return [s["Name"] for page in pages for s in page["SecretList"] if s["Name"].startswith(_PREFIX)]


def handler(event, context):
    if event.get("reconcile"):
        names = _all_shared_secret_names()
    else:
        params = (event.get("detail") or {}).get("requestParameters") or {}
        secret_id = params.get("secretId") or params.get("name")
        if not secret_id:
            print("건너뜀(대상 이름이 없는 이벤트)")
            return {"results": {}}
        if secret_id.startswith("arn:"):
            # ARN에는 접두사가 그대로 들어 있다. 대상이 아니면 조회하지 않는다 (조회 권한도 없다)
            if f":secret:{_PREFIX}" not in secret_id:
                return {"results": {}}
            secret_id = _secrets.describe_secret(SecretId=secret_id)["Name"]
        if not secret_id.startswith(_PREFIX):
            return {"results": {}}
        names = [secret_id]

    return {"results": {name: _sync(name) for name in names}}
