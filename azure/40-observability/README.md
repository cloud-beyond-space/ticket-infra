# AKS → EKS 헬스 체크

Azure AKS에서 AWS Backend의 /healthz와 /readyz를 검사하는 [AKS 설정](../../modules/monitoring/overlays/aks)을 불러온다. 공통 파일은 복사하지 않는다.

저장소 루트에서 아래 명령으로 검토한다.

~~~sh
kubectl kustomize azure/40-observability
~~~

**검토용 구성**에는 예시 주소와 replicas 0이 들어 있다. 이 경로를 운영 환경에 적용하거나 Argo CD 자동 동기화 대상으로 지정하면 기존 감시 Pod가 중지될 수 있다.

실제 배포 시에는 [공통 가이드](../../modules/monitoring/README.md)에 따라 monitoring 네임스페이스와 알림 Secret을 확인하고, AKS용 생성 명령에 AWS 내부 Backend 주소를 전달한다. AKS에는 generated/aks.yaml만 사용한다.
