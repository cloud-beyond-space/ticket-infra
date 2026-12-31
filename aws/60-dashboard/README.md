# 60-dashboard

CloudWatch 대시보드 2개(운영 화면, DR 훈련 화면)를 만든다.

- 순서: 맨 마지막. 50-edge(상태 확인 ID)와 앱 배포(ALB)가 끝나야 한다.
- 50-edge 에 `dr_switch` 변수가 들어가 있어야 한다(스위치 · AWS Gate 상태 확인 ID 를 읽는다).
