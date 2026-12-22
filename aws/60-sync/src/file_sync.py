"""6-1. 파일 AWS → Azure (S3 → Blob Storage).

무한 반복 방지: Azure 쪽 함수가 S3에 쓴 객체에는 메타데이터 synced-from=azure 가 붙어 있다. 그런 객체는 넘기지 않는다.
이 함수가 Blob에 쓸 때는 synced-from=aws 를 붙여, Azure 쪽 함수가 같은 방식으로 거르게 한다.
"""
import os
import urllib.parse

import boto3
from botocore.exceptions import ClientError

import azure_client

_s3 = boto3.client("s3")
_BUCKET = os.environ["FILES_BUCKET"]
_BASE = f"https://{os.environ['STORAGE_ACCOUNT_NAME']}.blob.core.windows.net/{os.environ['BLOB_CONTAINER']}"
_SCOPE = "https://storage.azure.com/.default"
_VERSION = {"x-ms-version": "2023-11-03"}


def _blob_url(key):
    return f"{_BASE}/{urllib.parse.quote(key, safe='/')}"


def _copy(key):
    try:
        obj = _s3.get_object(Bucket=_BUCKET, Key=key)
    except ClientError as err:
        if err.response["Error"]["Code"] in ("NoSuchKey", "404"):
            print(f"건너뜀(이미 지워짐): {key}")
            return "gone"
        raise
    if obj.get("Metadata", {}).get("synced-from") == "azure":
        print(f"건너뜀(Azure에서 온 객체): {key}")
        return "skipped"

    headers = {
        **_VERSION,
        "x-ms-blob-type": "BlockBlob",
        "x-ms-meta-syncedfrom": "aws",
        "Content-Type": obj.get("ContentType", "application/octet-stream"),
    }
    azure_client.call("PUT", _blob_url(key), _SCOPE, headers=headers, data=obj["Body"].read())
    print(f"복사함: {key}")
    return "copied"


def _delete(key):
    status, _, _ = azure_client.call("DELETE", _blob_url(key), _SCOPE, headers=_VERSION, ok_missing=True)
    print(f"지움: {key}" if status != 404 else f"이미 없음: {key}")
    return "deleted" if status != 404 else "absent"


def _reconcile():
    """S3에는 있고 Blob에는 없는 객체를 채운다. 지워진 것의 정리는 하지 않는다 (잘못 지우는 쪽이 더 위험하다)."""
    results = {}
    for page in _s3.get_paginator("list_objects_v2").paginate(Bucket=_BUCKET):
        for item in page.get("Contents", []):
            key = item["Key"]
            status, _, _ = azure_client.call("HEAD", _blob_url(key), _SCOPE, headers=_VERSION, ok_missing=True)
            if status == 404:
                results[key] = _copy(key)
    return results


def handler(event, context):
    if event.get("reconcile"):
        return {"results": _reconcile()}

    key = event["detail"]["object"]["key"]
    if event["detail-type"] == "Object Deleted":
        return {"results": {key: _delete(key)}}
    return {"results": {key: _copy(key)}}
