# 50-edge

사용자가 들어오는 입구와 리전 장애 조치다. Route 53, 인증서, CloudFront, WAF, 상태 확인, 장애 조치 레코드를 만든다.

## 순서

ALB는 Terraform이 아니라 앱을 배포할 때 생긴다. 그런데 ALB에 붙일 인증서는 이 계층이 만든다. 그래서 두 번에 나눠 적용한다.

1. 호스팅 영역과 ALB용 인증서만 먼저 만든다.
   ```
   terraform apply -target=aws_acm_certificate_validation.origin
   ```
   도메인을 다른 곳에서 샀다면 `terraform output name_servers` 값을 그곳에 등록해야 인증서 검증이 끝난다.
2. `terraform output acm`의 origin 값을 앱 매니페스트(`k8s/overlays/eks-https`)의 인증서 자리에 넣고 앱을 배포한다. 이때 ALB가 생긴다.
3. 나머지를 적용한다.
   ```
   terraform apply
   ```

## 넣어야 하는 값

`terraform.tfvars.example`을 `terraform.tfvars`로 복사해 채운다. `azure_appgw_ip`는 Azure 쪽 Application Gateway를 만든 뒤에 나온다.

## 알아 둘 것

- 상태 확인은 사용자 주소가 아니라 ALB 주소(`aws-origin`)를 본다. 사용자 주소를 보면 전환 뒤에는 Azure를 보게 된다.
- 감지 시간은 대략 `request_interval × failure_threshold`다. 지금 값은 30초 × 3번이다. DR 테스트에서 이 값을 바꾸면 RTO가 달라지므로 측정 전에 정한다.
- 장애 조치는 DNS만 바꾼다. Azure 쪽 확장과 MySQL 승격은 따로 한다.
- 복귀(페일백)는 상태 확인이 다시 성공하면 DNS가 스스로 AWS로 돌아온다. 데이터를 되돌리기 전에 돌아오면 안 되므로, 복귀 절차 동안에는 상태 확인의 "상태 반전(Invert)"을 켜 두고 데이터 복귀가 끝난 뒤 푼다. 상태 확인을 비활성으로 두면 정상으로 취급되어 바로 AWS로 돌아오므로 쓰지 않는다.
