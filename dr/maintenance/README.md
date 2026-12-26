# 점검 페이지

장애 때(CloudFront 오류 응답 → 서울 밖 S3)와 페일백 때(App Gateway 사용자 지정 502 오류 페이지 → Azure Blob) 같은 파일을 쓴다.
사용자는 어느 쪽에서 오는지 구분하지 못한다.

- 외부 파일(폰트, 이미지, 스크립트)을 부르지 않는다. 장애 중에는 서비스 주소의 자원을 받을 수 없다
- 상태 코드는 이 파일이 아니라 앞단이 정한다: CloudFront 503, App Gateway 502. 200이면 Route 53이 정상으로 본다
- 점검 판정 문구: `점검` (dr/verify 의 MAINT_MARKER)
- 30초마다 새로고침해서 복구 뒤 사용자가 저절로 돌아간다

연결(인프라 변경, 팀장 승인 필요)
- AWS: 50-edge CloudFront custom_error_response 502/503/504 → S3(서울 밖) /index.html, 응답 코드 503, 오류 캐시 10초
- Azure: App Gateway custom error page 502 → Blob 공개 URL (App Gateway는 HTML 파일 URL을 요구한다)
