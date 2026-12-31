# DR 감시 화면(dr-watch) 설계

작성: 2026-12-18. 팀장 승인: 2026-12-18. 만든 뒤 달라진 점은 맨 아래 "만들면서 바뀐 것"에 적는다.

## Context

고객 요청(노션 "DR 때 지켜봐야 할 구성"): DR 시연 때 모니터 한 장에 띄울 화면. 두 가지를 보여 준다. 서비스가 정상에서 비정상으로 바뀌는 것, 그리고 DR을 하면 Azure에 필요한 것들이 생기는 것. 5초마다 갱신, 숫자는 "현재/목표", 색은 초록(정상)·회색(없음·대기)·노랑(생성 중·복제본)·빨강(비정상).

팀장 결정: 팀장 PC에서 돌려 테스트하고 필요한 팀원에게 소스 코드를 넘긴다. 시연 화면에 더해 시간표, 회차 기록, 구성 비교도 전부 유지한다.

앞선 설계에서 바뀌는 점: Azure 값을 `DR/Test` 지표로만 받으려던 것을 버리고, PC가 Azure를 직접(읽기 전용) 조회한다. 고객 화면의 AKS 노드·파드, MySQL, App Gateway는 지표로는 5초 단위로 볼 수 없기 때문이다.

방금 확인한 사실(2026-12-18, 읽기 조회):

- 팀장 PC는 Azure에 로그인돼 있고(구독 KDT13) AKS, MySQL, App Gateway가 조회된다.
- 서비스 주소는 `ticket.nyannyanpunch.cloud`. Route 53 장애 조치 레코드로 주(PRIMARY)는 CloudFront, 보조(SECONDARY)는 Azure IP 하나다. DNS 응답만으로 AWS와 Azure가 구분된다.
- Azure: AKS `...-aks-main`(노드 풀 system 1, user 1~2), MySQL `otuticket-dev-uhyw-mysql`(Ready), App Gateway `...-agw-main`(Running). Front Door는 없다.
- PC의 kubectl에는 접속 설정이 하나도 없다.

## 디자인

### 첫 탭: 시연 화면 (고객 요청 배치 그대로)

```
┌────────────────────────────────────────────────────────────────────┐
│ 서비스 헬스   ● 정상          응답: AWS            14:05:22 UTC    │
│ ticket.nyannyanpunch.cloud  200  81ms              (23:05:22 KST)  │
├─────────────────────────────────┬──────────────────────────────────┤
│ AWS 서울                        │ Azure Korea Central              │
│  Route 53 헬스  ● 정상          │  AKS 노드     ● 2/2              │
│  ALB 대상       ● 4/4           │  앱 파드      ● 2/2              │
│  EKS 노드       ● 3/3           │  MySQL        ● 복제본           │
│  앱 파드        ● 6/6           │  App Gateway  ● 대기             │
│  RDS            ● 살아 있음     │                                  │
└─────────────────────────────────┴──────────────────────────────────┘
  [시연 화면] [시간표] [회차 기록] [구성 비교]
```

- 한 장에 다 들어오고 멀리서도 읽히게 글자를 크게 한다. 값이 바뀐 칸은 몇 초 동안 강조된다.
- 색 규칙은 고객 요청 그대로. 조회에 실패한 칸은 회색 "조회 안 됨"과 이유를 적고, 0이나 정상으로 채우지 않는다.
- Route 53 헬스는 AWS 쪽만 보므로 Azure로 넘어가 서비스 헬스가 초록이 돼도 이 칸은 빨강으로 남는다(고객 요청의 핵심 장면).

### 칸별 값과 출처

| 칸 | 값 | 출처(전부 읽기) | 주기 |
|---|---|---|---|
| 서비스 헬스 | 정상·비정상, 응답한 곳(AWS·점검 페이지·Azure) | PC에서 서비스 주소 `/health` 호출, 공개 DNS 조회 | 5초 |
| Route 53 헬스 | 정상·비정상 | Route 53 상태 확인 상태 조회 | 15초 |
| ALB 대상 | healthy/전체 | 대상 그룹 상태 조회 | 15초 |
| EKS 노드, 앱 파드 | Ready/전체, Ready/목표 | kubectl get (EKS) | 5초 |
| RDS | 살아 있음·응답 없음 | RDS 인스턴스 상태 조회 | 15초 |
| AKS 노드, 앱 파드 | 없음 → Ready/목표 | kubectl get (AKS). AKS가 없으면 "없음" | 5초 |
| MySQL | 복제본·승격, 백업 전략은 없음→생성→복원 | Azure MySQL 상태와 `read_only` 서버 설정 조회 | 15초 |
| App Gateway | 대기·정상 | 백엔드 상태 조회 | 15초 |

고객 요청은 전체 5초 갱신이다. PC에서 직접 부르는 것과 kubectl은 5초로 하고, 클라우드 API 조회는 응답이 느리고 호출 제한이 있어 15초로 한다. 화면은 5초마다 다시 그린다.

"응답한 곳" 판정: DNS 응답이 Azure 보조 IP면 Azure. CloudFront면 상태 코드와 응답 헤더로 AWS(정상 응답)와 점검 페이지(CloudFront 오류 응답)를 가른다. 점검 페이지를 가르는 정확한 헤더·상태 코드는 만들 때 실제 응답을 보고 설정값으로 정한다.

### 나머지 탭 (유지)

- 시간표: 칸 값이 바뀔 때마다 UTC 시각과 한 줄(예: `14:02:10 AWS 앱 파드 6/6 → 0/6`).
- 회차 기록: 구성(웜·파일럿·백업·약식)과 회차를 골라 시작. 단계 시각 T0~T7과 페일백 시작·끝을 버튼으로 찍고, `DR/Test`의 `DRPhase`가 올라오면 자동으로 찍는다. 전체 RTO = T6 − T0, 기술 RTO = T6 − T2. RPO와 사라진·이중 예매 건수는 직접 입력.
- 구성 비교: 구성별 회차 표와 중앙값, CSV 내보내기.
- `DR/Test` 지표(복제 지연, heartbeat 나이 등)는 올라오면 회차 기록 탭에 보조 값으로 보여 준다. 지금은 0개다.

## 구현 계획

위치: `C:\Users\이현수\Desktop\최종프로젝\dr-watch\`. 파이썬 3.11 이상, 설치할 것은 `boto3`(테스트용 `pytest`). Azure는 PC의 `az` 명령을, 클러스터는 `kubectl`을 읽기 명령으로만 부른다. 웹 서버·저장은 표준 라이브러리, 화면은 빌드 없는 HTML·JS.

```
dr-watch/
  README.md             설치, 접속 설정, 실행, 필요한 읽기 권한
  config.example.json   AWS 프로필·리전, 서비스 주소, Azure 자원 이름, 워크로드, 색 기준
  requirements.txt  .gitignore(config.json, *.sqlite3, kube/)
  drwatch/
    config.py     설정 읽기와 검증
    probes.py     공개 DNS 조회, 서비스 주소 호출
    aws.py        Route 53 상태 확인, ALB 대상 상태, RDS 상태, CloudWatch DR/Test (읽기 호출만)
    azure.py      az 읽기 명령: AKS 존재·상태, MySQL 상태·read_only, App Gateway 백엔드 상태
    kube.py       kubectl get nodes/deploy (EKS, AKS 각각 전용 접속 파일 사용)
    judge.py      응답한 곳 판정, 칸별 값과 색 (순수 함수)
    timeline.py   스냅샷 비교 → 시간표 줄 (순수 함수)
    runs.py       회차, 단계 시각, RTO·중앙값 (순수 함수 + 저장)
    store.py      SQLite
    collector.py  주기별 수집 스레드, 스냅샷 조립. 한 출처가 실패해도 나머지는 계속
    server.py     127.0.0.1 웹 서버, /api/state·events·runs
    __main__.py   python -m drwatch
  web/index.html, app.js, style.css
  tests/          judge, timeline, runs, 조회 실패 처리
```

순서(순수 함수는 테스트를 먼저 쓴다):

1. 뼈대와 설정.
2. `judge.py`, `timeline.py`, `runs.py`와 테스트.
3. 클러스터 접속 파일 만들기: `aws eks update-kubeconfig`와 `az aks get-credentials`를 `dr-watch/kube/` 안의 전용 파일로 받는다. PC의 기본 kubectl 설정은 건드리지 않는다. README에 같은 명령을 적는다.
4. `probes.py`, `aws.py`, `azure.py`, `kube.py`.
5. `store.py`, `collector.py`, `server.py`.
6. 화면(시연 화면 먼저, 그다음 세 탭).
7. 실제 계정으로 확인, README 마무리, 설계 문서(`dr-watch/docs/2026-12-18-dr-watch-design.md`)를 이 내용으로 갱신.

지키는 것: AWS는 Get·List·Describe 호출만, `az`는 show·list 계열만, kubectl은 `get`만. 키와 비밀번호는 코드·예시·화면·로그에 넣지 않고 DB에 접속하지 않는다. 클라우드 자원과 다른 세션이 만지는 저장소 경로는 건드리지 않는다. 커밋·푸시는 하지 않는다.

## 확인 방법

- `pytest`: 응답한 곳 판정, 칸별 색, 시간표 생성, RTO·중앙값, 조회 실패 시 회색 처리.
- `python -m drwatch` 실행 후 브라우저 창에서 `http://127.0.0.1:8787`을 열어 화면을 찍어 보여 준다. 각 칸 값을 같은 시각의 CLI 조회 결과(대상 그룹, 노드·파드 수, MySQL, App Gateway)와 대조한다.
- 회차 하나를 시험으로 만들어 단계 버튼, RTO 계산, CSV 내보내기를 확인한 뒤 시험 기록을 지운다.
- 확인하지 못하는 것: 값이 실제로 바뀌는 장면(파드 0, 점검 페이지, Azure 전환, MySQL 승격). 자원을 일부러 바꾸지 않으므로 색·문구 전환은 단위 테스트로만 확인하고, 실제 장면은 DR 실험 때 확인한다.

## 정해지지 않은 것

- MySQL "복제본·승격" 판정. 비밀번호 없이 볼 수 있는 `read_only` 설정으로 가른다는 것은 제 추정이다. DR팀 승격 스크립트가 이 값을 바꾸는지 확인해야 하고, 아니면 DR팀이 올릴 `DR/Test` 지표로 바꾼다.
- 점검 페이지를 가르는 응답 헤더·상태 코드. 실제 응답을 보고 정한다.
- 고객 예시의 목표 수(노드 3, 파드 6)는 예시다. 화면은 실제 목표 수를 읽어 보여 준다(지금 AKS 노드 풀은 system 1, user 1~2).
- 팀원 PC에서 돌리려면 AWS·Azure 읽기 권한과 `az`, `kubectl` 설치가 필요하다.

## 만들면서 바뀐 것

- 설치할 것을 없앴다. `boto3` 대신 PC의 `aws` 명령을, `pytest` 대신 표준 `unittest`를 쓴다.
- 헬스 경로는 `/health`가 아니라 `/healthz`다. `/health`는 첫 화면(HTML)을 돌려준다.
- MySQL 역할은 `read_only` 설정으로 가를 수 없었다(복제 중인데도 OFF였다). `DR/Test`의 `ReplicaRunning` 지표가 올라오면 복제본·승격을 표시하고, 그 전에는 "Ready · 역할 확인 불가"다.
- AKS는 `kubelogin` 없이 `az` 로그인 토큰으로 읽는다. 쿠버네티스 읽기 권한이 없으면 노드 수는 Azure 관리 API 값으로 보여 주고 앱 파드는 "조회 안 됨"이다.
- 점검 페이지 판정: CloudFront가 오류 응답을 냈거나(`X-Cache: Error from cloudfront`), 500번대이거나, 200인데 JSON이 아닐 때.
