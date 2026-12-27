[DR] AWS Primary 서비스 종합 상태 감시

■ 감시 대상
- 서비스: Ticket Service
- Primary: AWS Seoul (ap-northeast-2)
- DR: Azure Korea Central
- 모니터링 리전: us-east-1
- 지표: Route 53 HealthCheckStatus (AWS Gate)

■ 경보 발생 조건
- AWS Gate 상태값 1 미만
- 1분 단위 3회 연속 비정상

■ 장애 발생 시 확인 사항
1. AWS Origin 서비스 상태 확인
2. AWS Switch ALLOW/DENY 상태 확인
3. CloudFront 및 ALB 5xx 오류 확인
4. EKS Pod 및 RDS 상태 확인
5. Azure DR 환경 및 데이터 복제 상태 확인

■ 대응 절차
- 배포, DB 장애 조치, 계획된 점검 여부 확인
- 리전 장애 여부 판단 및 DR 담당자 호출
- DR 선언 여부 결정 후 전환 절차 진행

본 경보는 DR 판단을 위한 알림이며 자동 전환을 수행하지 않습니다.