# 60-sync

AWS에서 Azure로 가는 동기화다 (기술 문서 5-1, 6-1). Azure에서 AWS로 오는 쪽(5-2, 6-2)은 Azure Functions라 `azure/` 아래에 둔다.

| 함수 | 언제 실행되나 | 하는 일 |
|---|---|---|
| secret-sync | Secrets Manager 값이 바뀔 때, 하루 1회 | `ticketing/shared/`로 시작하는 비밀 값을 Key Vault에 쓴다 |
| file-sync | S3에 객체가 올라오거나 지워질 때, 하루 1회 | 파일 버킷의 객체를 Blob Storage에 쓰거나 지운다 |

## 먼저 있어야 하는 것

- `15-vpn`이 적용돼 터널이 연결돼 있어야 한다.
- Azure 쪽 Key Vault, Storage 계정, Private Endpoint가 있어야 한다. `terraform.tfvars`에 넣을 값이 거기서 나온다.
- Azure 서비스 주체 하나. Key Vault에는 "Key Vault Secrets Officer", Storage에는 "Storage Blob Data Contributor" 역할을 준다.

## 적용한 뒤 한 번 할 일

Azure 서비스 주체 정보를 비밀 값에 넣는다. Terraform에는 넣지 않는다.

```
aws secretsmanager put-secret-value --secret-id ticketing/sync/azure --secret-string file://azure.json
```

`azure.json`의 형식은 `{"tenant_id": "...", "client_id": "...", "client_secret": "..."}`이다. 넣은 뒤 파일은 지운다.

## 알아 둘 것

- 실패한 호출은 두 번 더 시도한 뒤 SQS 대기열(`...-sqs-sync-dlq`)에 쌓인다.
- 파일은 메모리에 올려서 옮긴다. 큰 파일을 다루려면 `locals.tf`의 `memory_size`와 `timeout`을 늘린다.
- 비밀 값 변경 이벤트는 CloudTrail을 거쳐 온다. 계정의 감사 추적이 꺼져 있으면 이벤트가 오지 않고 하루 1회 보정만 동작한다.
- 이 코드는 실제 Azure 자원에 붙여 실행해 보지 않았다. 처음 적용할 때 함수를 수동으로 한 번 실행해 로그를 확인한다.
