# Ticket Service | Warm Standby 양방향 헬스 체크
인프라팀 검토용. 기존 warm-aks 단방향 초안과 동시에 배포하지 않는다. 기존 Prometheus가 있으면 중복 배포 전에 해당 팀과 수집·경보 규칙 통합을 협의한다.

|배포 위치|검사 대상|검토본|
|---|---|---|
|서울 EKS|Azure AKS 전용 내부 Backend|rendered/eks.yaml|
|Korea Central AKS|서울 EKS 전용 내부 Backend|rendered/aks.yaml|

## 인프라팀 확인 사항
- 두 클러스터의 계정, 컨텍스트, monitoring Namespace 소유자와 Argo CD 배포 경로를 확인한다. namespace.yaml은 없는 곳에만 별도로 사용한다.
- VPN을 통해 각 Pod에서 해석 및 연결되는 상대편 고정 내부 원본 주소가 필요하다. 예매 도메인처럼 DR 전환 시 대상이 바뀌는 주소나 Pod IP는 제외한다. 양방향 라우팅, 방화벽, DNS, 인증서 신뢰, 이미지 다운로드를 확인한다.
- 양쪽 Backend가 GET /healthz 에 HTTP 200과 status=ok, /readyz 에 HTTP 200과 status=ready를 반환해야 한다. MySQL 확인이 포함된 readyz는 Azure 대기 모드에서도 정상 응답 가능한지 먼저 확인한다. 대기 중 503이 정상인 경우 규칙을 조정하기 전 활성화하지 않는다. DNS 장애조치 전용 /api/health/writable은 호출하지 않는다.
- Alertmanager는 local-only 수신기로 외부 전송을 하지 않는다. 기존 Gmail·Jira는 CloudWatch SNS 및 Azure 작업 그룹에서 유지한다. 기존 배포에는 렌더링 예제를 그대로 적용하지 않는다. 실제 대상 URL과 Azure remote_write, Workload Identity를 유지해야 한다.
- 클러스터별 요청량 합계 CPU 150m, 메모리 272Mi. 단일 Pod 안에 3개 컨테이너를 배치하고 통신은 loopback으로 제한한다. 별도 Service, 외부 포트, Operator, 클러스터 RBAC 불필요. 운영 이력 영속화 및 고가용성은 별도 협의한다.

## 렌더링 및 배포 전 검증
rendered와 overlays는 검토 전용이다. replicas 0이므로 실행 중인 환경에 덮어쓰지 않는다. Node.js 18 이상과 kubectl이 있는 환경에서 아래 변수를 실제 값으로 설정한 뒤 실행한다. 주소는 포트 포함 가능하며 경로나 마지막 슬래시를 제외한다. 가급적 HTTPS 사용.

~~~powershell
node render.cjs eks $env:AKS_BACKEND_ORIGIN
if ($LASTEXITCODE -ne 0) { throw 'EKS render failed' }
node render.cjs aks $env:EKS_BACKEND_ORIGIN $env:REMOTE_WRITE_URL $env:REMOTE_WRITE_CLIENT_ID $env:REMOTE_WRITE_TENANT_ID
if ($LASTEXITCODE -ne 0) { throw 'AKS render failed' }
kubectl --context $env:EKS_CONTEXT apply --dry-run=server -f generated/eks.yaml
kubectl --context $env:AKS_CONTEXT apply --dry-run=server -f generated/aks.yaml
~~~

AKS는 검사 결과를 Azure Monitor 작업 영역으로 보낸다(remote_write). 뒤의 세 값은 azure/bootstrap-monitor-prometheus 에서 terraform output remote_write 의 url, client_id, tenant_id다. 인증은 Workload Identity이며 ServiceAccount monitoring/ticket-dr-probe-writer 를 함께 만든다. probe_success, probe_http_status_code, probe_duration_seconds 3종만 보내고 dr_source=aks-dev 라벨을 붙인다. EKS는 보내지 않는다.

두 컨텍스트가 비어 있지 않고 올바른 계정인지 먼저 확인한다. 생성된 generated 파일은 replicas 1이다. 실패 시 이전 생성본을 사용하지 않는다. 각 Argo CD 앱에 해당 클러스터의 생성본 하나만 전달한다. 전체 폴더를 재귀 동기화하지 않는다. 같은 루트의 base와 overlays는 소스이며 render.cjs는 배포를 수행하지 않는다.

## 검증 및 복구
1. 개발 환경부터 하나씩 배포한다. 각 클러스터에서 3개 컨테이너 로그와 규칙 로딩 확인. kubectl --context <context> -n monitoring port-forward deployment/ticket-warm-monitor 9090:9090 으로 접속한다.
2. Prometheus에서 up{job="ticket-remote"}와 probe_success{job="ticket-remote"}가 각각 두 시계열 모두 1인지 확인한다. probe_http_status_code와 probe_duration_seconds도 확인한다.
3. 별도 테스트 대상에서 503을 2분 이상 유지한 뒤 복원한다. 양쪽 각각 로컬 경보 상태 변화와 source_site, target_site, check를 확인한다. 정상 운영 서비스 및 VPN은 변경하지 않는다.
4. 검사 간격 30초, 검사 제한 5초, 실패 지속 2분, 평가 간격 30초, 외부 알림은 각 클라우드 규칙 기준이다. TicketProbeDataMissing은 수집 누락이다. 실패 알림 해제만으로 복구를 판단하지 말고 probe_success 1을 확인한다.
5. 양쪽 동시 실패 시 VPN과 DNS를 먼저 점검하고 Route 53, CloudWatch, Azure Monitor와 대조한다. 자동 DR 전환은 없다. 감시 Pod 자체 중단은 각 클라우드에서 별도 감시한다.
6. 이전 Git 버전으로 되돌린다. 최초 배포 철회 시 해당 앱 전용 Deployment와 ConfigMap만 대상으로 한다. 공유 Namespace 및 Secret은 유지한다. emptyDir 데이터는 Pod 교체 시 사라진다. 24시간 또는 512MB 보존 설정은 영속성 보장이 아니다.
7. 로컬 구조 검증은 별도 환경에 yaml@2 모듈을 설치하고 node verify.cjs 실행. 실제 이미지 시작, promtool, amtool, 서버 검증 및 네트워크·알림 실증은 별도다.
