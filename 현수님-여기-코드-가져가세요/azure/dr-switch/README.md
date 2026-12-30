# dr-switch

DR 스위치 파일(`aws-allowed.txt`)을 두는 Azure 스토리지 정적 웹사이트. DR 팀이 추가했다. 변경 기록은 저장소 루트의 `DR-CHANGES.md`.

```bash
cd azure/dr-switch
terraform init -backend-config=env.dev.backend.hcl
terraform apply            # 첫 apply가 Blob 403으로 실패하면 역할이 퍼질 때까지 잠시 뒤 다시 apply
terraform output web_host  # aws/50-edge 의 dr_switch.host 에 넣는다
curl -s "$(terraform output -raw switch_url)"   # ALLOW
```

값 바꾸기 (apply 하지 않는다)

```bash
ACC=$(terraform output -raw account_name)
echo -n DENY > /tmp/aws-allowed.txt     # 또는 ALLOW
az storage blob upload --account-name "$ACC" -c '$web' -n aws-allowed.txt -f /tmp/aws-allowed.txt \
  --content-type text/plain --overwrite --auth-mode login
curl -s "$(terraform output -raw switch_url)"
```

Route 53 반영까지 약 1~2분(30초 간격 3회). 파일을 못 읽으면 DENY와 같이 취급되어 AWS로 돌아오지 못한다. 바꾼 뒤 반드시 curl로 확인한다.
