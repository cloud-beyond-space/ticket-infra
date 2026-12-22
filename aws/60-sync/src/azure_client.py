"""Azure 호출에 공통으로 쓰는 부분. 표준 라이브러리와 boto3만 쓴다 (Lambda에 따로 묶어 올릴 패키지가 없다)."""
import json
import os
import urllib.error
import urllib.parse
import urllib.request

import boto3

_secrets = boto3.client("secretsmanager")
_credential = None
_tokens = {}


def _load_credential():
    """Azure 서비스 주체 정보를 Secrets Manager에서 읽는다. 실행 환경이 살아 있는 동안 한 번만 읽는다."""
    global _credential
    if _credential is None:
        raw = _secrets.get_secret_value(SecretId=os.environ["AZURE_CREDENTIAL_SECRET"])["SecretString"]
        _credential = json.loads(raw)
    return _credential


def token(scope):
    """Entra ID에서 액세스 토큰을 받는다. scope 예: https://vault.azure.net/.default"""
    if scope in _tokens:
        return _tokens[scope]
    cred = _load_credential()
    body = urllib.parse.urlencode({
        "grant_type": "client_credentials",
        "client_id": cred["client_id"],
        "client_secret": cred["client_secret"],
        "scope": scope,
    }).encode()
    url = f"https://login.microsoftonline.com/{cred['tenant_id']}/oauth2/v2.0/token"
    with urllib.request.urlopen(urllib.request.Request(url, data=body, method="POST"), timeout=10) as res:
        _tokens[scope] = json.loads(res.read())["access_token"]
    return _tokens[scope]


def call(method, url, scope, headers=None, data=None, ok_missing=False):
    """Azure REST 호출. (상태 코드, 본문, 응답 헤더)를 돌려준다. ok_missing이면 404를 오류로 보지 않는다."""
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Authorization", f"Bearer {token(scope)}")
    for key, value in (headers or {}).items():
        req.add_header(key, value)
    try:
        with urllib.request.urlopen(req, timeout=30) as res:
            return res.status, res.read(), dict(res.headers)
    except urllib.error.HTTPError as err:
        if err.code == 404 and ok_missing:
            return 404, b"", dict(err.headers)
        # 본문에는 비밀 값이 없다. 원인을 로그에 남기고 실패시켜 재시도와 DLQ로 넘긴다
        print(f"Azure 호출 실패: {method} {url.split('?')[0]} -> {err.code} {err.read()[:300]!r}")
        raise
