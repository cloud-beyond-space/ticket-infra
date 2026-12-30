# aws/shared

앱 이미지 저장소(ECR) 두 개를 만든다: `overtheuniverse-ticketservice-ecr-backend`, `overtheuniverse-ticketservice-ecr-frontend`.

Azure 의 `azure/shared`(ACR)와 같은 자리다. 다른 폴더를 지웠다 다시 올려도 이미지는 남아야 하므로 `prevent_destroy` 를 걸었고, GitHub Actions 목록에 넣지 않는다. `bootstrap`, `00-iam` 처럼 한 번만 직접 적용한다.

```bash
terraform init
# 저장소가 아직 없을 때
terraform apply
# 저장소가 이미 있을 때(예전에 30-compute 가 만든 것). 새로 만들지 않고 state 로 가져온다
terraform apply -var import_existing=true
```

- 예전에는 `aws/30-compute` 가 만들었다. `30-compute` 를 한 번 apply 하면 그쪽 state 에서 빠지고, AWS 의 저장소는 지워지지 않는다(`removed` 블록).
- `30-compute` 의 output `ecr` 은 이름으로 주소를 조립하므로 `deploy/aws/apply.sh` 는 그대로 동작한다.
