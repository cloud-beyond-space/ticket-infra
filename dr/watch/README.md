# dr-watch

평소와 DR 상황을 같은 화면에서 보는 감시 화면이다. DR 판단에 쓰이는 지표만 골라 판단 순서대로 보여 준다. 자기 PC(나중에는 DR 실행 VM)에서 돌리고 브라우저로 본다.

- 운영 탭: DR팀 사전 점검(판단 0번) 결과와, 값이 나빠지면 판단의 갈림이 바뀌는 운영 지표. 지표마다 어느 판단에 쓰이는지 적혀 있다
- DR 흐름 탭: 감지 → 판단 1~6번 → 전환 → 복귀. 판단 값은 DR팀 스크립트(`ticket-infra`의 `dr/check`)를 그대로 돌린 결과다. 사람 승인 지점의 목표 시간과 승인 버튼이 있다
- 경보가 울리면 어느 탭에서든 팝업이 뜬다(소리는 켜고 끌 수 있다). 확인한 사람과 시각이 남는다
- 비용 탭: AWS Cost Explorer와 Azure Cost Management에서 이번 달 비용을 읽는다

- 서비스가 정상에서 비정상으로, 다시 정상으로 바뀌는 것(응답한 곳: AWS → 점검 페이지 → Azure)
- AWS 쪽 자원이 내려가고 Azure 쪽 자원이 생기는 것(노드, 파드, MySQL, App Gateway)
- 상태가 바뀐 시각(시간표), 회차별 RTO·RPO 기록, 구성별 중앙값 비교

dr-watch가 직접 클라우드 자원을 바꾸는 명령을 부르지는 않는다. 쓰는 것은 이 기기의 SQLite 파일과 승인 파일(`dr/dr-logs/approval/approved-<ID>`)뿐이다. 다만 화면에서 DR팀의 전환·복귀 스크립트를 시작할 수 있고, 클라우드를 바꾸는 것은 그 스크립트다. 키나 비밀번호는 코드와 설정에 없고, 이 기기에 되어 있는 AWS·Azure 로그인을 그대로 쓴다.

이 화면은 서비스 경로 밖에 있다. 꺼져 있어도 DR은 터미널에서 같은 스크립트로 그대로 된다(승인은 터미널에서 yes). 공식 기록은 DR 스크립트 로그다. 그래서 DB 서버, 이중화, 배포 파이프라인을 붙이지 않았다. 일반 운영 감시(자원 사용률 전반, 로그)는 CloudWatch와 Azure Monitor에서 본다.

## 화면에서 전환·복귀 실행

옆 패널의 "DR 실행" 칸에서 DR팀 스크립트(`ticket-infra`의 `dr/failover.sh`, `dr/failback.sh`)를 시작한다. 스크립트를 다시 만든 것이 아니라 그대로 실행하고 출력을 보여 준다. 같은 스크립트를 터미널에서 실행해도 된다.

- 로그인한 계정만 실행할 수 있다. 계정이 하나도 없으면 실행 버튼이 열리지 않는다.
- 전환 시작은 판단 결과가 "DR 선언 판단"일 때만 열린다. 복귀 시작은 Azure MySQL이 승격 상태일 때만 열린다.
- 훈련처럼 판단 결과와 상관없이 실행해야 하면 사유를 적고 잠금을 푼다. 사유는 기록에 남는다.
- 한 번에 하나만 돈다. 시작한 계정, 시각, 잠금을 풀었는지, 종료 코드가 남고, 출력은 `dr/dr-logs/drwatch-<종류>-<시각>.log`에도 쓴다.
- 승인 질문에서는 "승인" 또는 "승인하지 않고 멈춤"을 누른다. 멈춤은 터미널에서 yes가 아닌 답을 친 것과 같아서 스크립트가 그 질문에서 끝난다.
- dr-watch를 끄면 스크립트는 다음 승인 질문에서 스스로 멈춘다. 진행 중이던 단계는 끝까지 간다.
- 스크립트가 중간에 멈췄으면 "이어서 할 단계"에 번호를 넣고 다시 시작한다(스크립트의 `FROM_STEP`).

## 장애 주입 (훈련)

훈련 회차를 시작하면 옆 패널에 "장애 주입 (훈련)" 칸이 나타난다. DR팀의 `dr/inject.sh`를 그대로 실행한다(인터넷 → ALB 80·443, 앱 → RDS 3306을 NACL로 막는다).

- 평소에는 칸 자체가 없다. 회차가 진행 중일 때만 보인다. 사유를 적어서 잠금을 푸는 길은 없다.
- 로그인한 계정이 "주입"이라고 직접 입력해야 버튼이 열린다. 스크립트의 확인 질문은 화면에서 이미 받았으므로 건너뛴다(`YES=1`).
- 주입이 끝난 시각이 그 회차의 T0로 찍힌다(출처 "주입 버튼").
- 주입돼 있는 동안 화면 위에 빨간 띠가 뜨고, 칸을 숨겨 놨더라도 다시 나타난다. "주입 해제"는 회차가 없어도 누를 수 있다.
- 주입 권한은 dr-watch가 켜 주지 않는다. DR 실행 VM에서는 DR팀이 훈련 때만 켠다(`aws/55-dr-control-plane`의 `allow_fault_injection`). 꺼져 있으면 스크립트가 권한 오류로 끝나고 그 출력이 화면에 보인다.
- 주입 상태(규칙 몇 개가 들어가 있는지)를 보려면 NACL ID가 필요하다. `dr_scripts.nacl_id`에 넣거나 `dr/check/dr-check.env`의 `NACL_ID`를 쓴다. ALB(public)와 DB 서브넷의 NACL이 다르면 둘을 공백으로 적는다(`./dr/inject.sh status`에 나온다).

## 로그인

```
python run.py add-user 이름     (비밀번호를 직접 친다. 8자 이상)
python run.py users
python run.py del-user 이름
```

계정이 하나도 없으면 로그인 없이 열린다(이 기기 안에서만 열릴 때). 계정을 만들면 그때부터 로그인이 필요하고, 승인과 경보 확인에 계정 이름이 남는다. `config.json`의 `bind`를 127.0.0.1이 아닌 주소로 바꾸려면 계정이 있어야 한다. 비밀번호는 해시로만 저장한다. 나중에 Azure 로그인으로 바꿀 때는 `drwatch/server.py`의 `_user()`만 바꾼다.

## 설정에 추가된 항목 (없어도 뜬다. 없는 기능의 칸은 "조회 안 됨")

| 항목 | 뜻 |
|---|---|
| `dr_scripts.repo_dir` | 적지 않는다. dr-watch가 `ticket-infra`의 `dr/watch/`에 있으면 같은 저장소의 `dr/` 스크립트를 쓴다. 다른 위치의 스크립트를 쓸 때만 그 `ticket-infra` 폴더를 적는다. 판단 스크립트와 승인 파일 위치를 여기서 찾는다. 스크립트 설정은 `dr/check/dr-check.env`에 둔다 |
| `aws.health_checks` | `{"origin": ID, "switch": ID, "gate": ID}`. Route 53 칸에 세 헬스 체크를 나란히 보여 준다 |
| `azure.prometheus_query_endpoint` | Azure Monitor 작업 영역의 Prometheus 쿼리 주소. AKS에서 본 AWS 경로(AKS → EKS)를 읽는다 |
| `ops.cross_namespace` | EKS → AKS 실패 지표의 네임스페이스 |
| `alarms.regions` | 경보를 읽을 리전. 기본은 us-east-1과 서울 |
| `cost.refresh_hours` | 비용 자동 조회 간격. AWS는 조회 한 번에 0.01달러다. 0이면 "지금 갱신"으로만 조회 |
| `cost.budget` | `{"aws": 달러, "azure": 원}`. 넣으면 예산 사용률이 나온다 |
| `cost.usd_krw` | 환율. 넣으면 두 클라우드 합계(원)가 나온다. 자동으로 받아 오지 않는다 |
| `cost.spike_ratio` | "평소보다 많이 나온 날"의 기준. 앞선 7일 평균의 몇 배인지. 기본 1.5 |
| `cost.azure_resource_groups_contain` | 이름에 이 글자가 든 리소스 그룹만 Azure 비용에 더한다(구독을 다른 팀과 같이 쓴다) |

## 조회 방식

AWS와 Azure는 라이브러리(`boto3`, `azure-identity`와 REST)로 직접 조회한다. 조회할 때마다 `aws`, `az` 명령을 새로 띄우지 않아서 가볍다(같은 조회 묶음이 57초에서 12초로 줄었다, 2026-12-29 측정). 로그인은 그대로 이 기기의 AWS 프로필과 az 로그인을 쓴다. VM에서는 `azure.credential`을 `"managed"`로 두면 관리 ID를 쓴다.

라이브러리가 설치돼 있지 않거나 `config.json`에 `"backend": "cli"`를 두면 예전처럼 명령으로 조회한다. 두 방식은 돌려주는 값이 같다. 쿠버네티스(`kubectl`)와 DR 판단 스크립트는 아직 명령으로 부른다.

## 값의 출처와 색 기준

화면의 운영 값에는 출처가 둘 중 하나로 붙는다(값에 마우스를 올리면 보인다).

- DR 판단 N번: DR팀 판단 스크립트(`dr/check`)가 읽는 값
- 모니터링 확인 순서 N번: 모니터링팀 보고서의 "운영자가 보는 순서"에 든 값

색 기준을 dr-watch가 따로 만들지 않는다. 판단 스크립트에 기준이 있는 값은 그 기준을, 모니터링팀이 경보를 걸어 둔 값은 그 경보의 상태를 색으로 쓴다. 둘 다 없는 값은 색 없이 숫자만 보여 준다. 평소에는 AKS backend가 0개라 EKS → AKS 실패가 정상이므로 "예상됨"으로 적는다.

환경 변수 `DRWATCH_PORT`로 포트를, `DRWATCH_DB`로 SQLite 파일 위치를 바꿀 수 있다. 같은 포트에 이미 켜 둔 dr-watch가 있으면 시작하지 않는다.

## 준비물

| 무엇 | 확인 명령 |
|---|---|
| Python 3.11 이상 | `python --version` |
| (권장) 라이브러리 `boto3`, `azure-identity` | `pip install -r requirements.txt` |
| AWS CLI와 프로필 `kdt13` | `aws sts get-caller-identity --profile kdt13` |
| Azure CLI 로그인 | `az account show` |
| kubectl | `kubectl version --client` |

프로필 이름이 다르면 `config.json`의 `aws.profile`을 고친다.

## 처음 한 번

```
git clone https://github.com/cloud-beyond-space/dr-watch.git
cd dr-watch
copy config.example.json config.json
python run.py setup-kube
```

`setup-kube`는 EKS와 AKS 접속 파일을 `kube/` 폴더에 만든다. PC의 기본 kubectl 설정은 건드리지 않는다. 클러스터를 다시 만들었으면 이 명령을 다시 돌린다.

## 실행

```
python run.py
```

브라우저에서 http://127.0.0.1:8787 을 연다. 끌 때는 터미널에서 Ctrl+C.

## 구성도 화면 (리액트)

`web-react/`에 구성도 중심 화면이 있다. 한 번 빌드해 두면 `python run.py`가 이 화면을 첫 화면으로 내려 준다.

```
cd web-react
npm install
npm run build
```

- 빌드 결과(`web-react/dist`)가 없으면 예전 화면이 그대로 뜬다. 예전 화면은 빌드 뒤에도 http://127.0.0.1:8787/classic/ 에서 볼 수 있다.
- 주소 끝에 `?demo`를 붙이면 클라우드 없이 예시 데이터로 훈련 한 회차를 넘겨 볼 수 있다.
- 화면을 고칠 때는 `python run.py`를 켜 둔 채 `npm run dev`로 띄운다(http://localhost:5173).
- 노드별 파드와 파드가 만들어진 순서는 `kubectl get pods`로 읽는다. 회차가 진행 중이면 회차 시작 뒤에 생긴 파드만 순서에 넣는다.
- "예정"이 붙은 값(Redis 상태, VPN 터널, 교차 헬스 체크, 복제 지연, read_only)은 아직 수집하지 않는다.
- 아이콘은 AWS Architecture Icons, Azure architecture icons, 쿠버네티스 커뮤니티 아이콘 원본이다.

## 분석 탭 (Claude API)

끝난 회차를 골라 "분석하기"를 누르면, 그 회차의 단계 시각과 그 사이 시간표, 같은 구성의 지난 회차 숫자를 Claude API에 보내고 정리한 글을 받는다. 글은 회차마다 하나씩 `drwatch.sqlite3`에 남고, 다시 누르면 새 글로 바뀐다. 버튼을 누를 때만 보낸다.

- 준비: `pip install anthropic`, 그리고 `ant auth login` (또는 환경 변수 `ANTHROPIC_API_KEY`). 키는 `config.json`에 넣지 않는다. ant CLI: https://platform.claude.com/docs/en/cli-sdks-libraries/cli/quickstart
- 비용은 Claude Console 계정에 붙는다. claude.ai 요금제와 별개다.
- 기본으로 `config.json`의 자원 이름, 서비스 주소와 IP, 12자리 계정 번호를 가려서 보낸다. 메모에 적은 다른 이름은 가려지지 않는다.
- 설정: `"ai": {"model": "claude-opus-5-6", "mask": true}`. 없으면 이 값으로 돈다.
- 파드 로그와 쿠버네티스 이벤트는 수집하지 않으므로, 글에 나오는 원인은 추정이다.

## 화면 읽는 법

색: 초록 정상, 회색 없음·대기·조회 안 됨, 노랑 생성 중·복제본, 빨강 비정상. 숫자는 현재/목표다.

| 칸 | 값 | 갱신 |
|---|---|---|
| 서비스 헬스 | 서비스 주소 `/healthz` 결과와 응답한 곳 | 5초 |
| Route 53 헬스 | AWS 쪽 상태 확인. Azure로 넘어간 뒤에도 AWS가 복귀할 때까지 빨강이다 | 15초 |
| ALB 대상 | healthy/전체 | 15초 |
| EKS 노드, 앱 파드 | Ready/전체, Ready/목표. 파드를 0으로 내려도 분모는 직전 목표를 쓴다(6/6 → 0/6) | 5초 |
| RDS | 살아 있음 / 응답 없음 | 15초 |
| AKS 노드, 앱 파드 | 없음 → Ready/목표 | 5초 |
| MySQL | 없음 → 생성 중 → 복제본 → 승격 | 15초 |
| App Gateway | 대기 → 정상 | 15초 |

값을 읽지 못한 칸은 0이나 정상으로 채우지 않고 "조회 안 됨"과 이유를 보여 준다.

탭

- 시간표: 칸 값이 바뀔 때마다 UTC 시각과 한 줄.
- 회차 기록: 구성(웜, 파일럿, 백업, 약식)과 회차를 골라 시작하고 단계 버튼(T0~T7, 페일백 시작·끝)으로 시각을 찍는다. 찍힌 버튼을 다시 누르면 시각을 고친다. 전체 RTO = T6 − T0, 기술 RTO = T6 − T2. RPO와 예매 건수는 직접 넣는다.
- 구성 비교: 끝난 회차의 구성별 중앙값. CSV로 내보낼 수 있다.

기록은 PC의 `drwatch.sqlite3` 파일에 쌓인다. PC끼리 합쳐지지 않는다.

## 지금 알려진 한계

- Azure 앱 파드가 "조회 안 됨(읽기 권한 없음)"이면 Azure 계정에 AKS 쿠버네티스 읽기 역할(Azure Kubernetes Service RBAC Reader)이 없는 것이다. Azure 담당자에게 요청한다. 그동안 AKS 노드는 Azure 관리 API의 노드 풀 수로 보여 준다.
- MySQL의 복제본·승격 구분은 `DR/Test` 네임스페이스의 `ReplicaRunning` 지표가 올라와야 나온다. 그 전에는 "Ready · 역할 확인 불가"다.
- 단계 자동 기록은 `DR/Test`의 `DRPhase` 지표가 올라와야 된다. 그 전에는 버튼으로 찍는다.
- `DRPhase`는 10초마다 읽는다. 1분 단위 지표면 값이 바뀐 것을 알아챈 시각으로 찍어서 10초쯤 늦고, 같은 1분 안에 단계가 둘 바뀌면 하나만 보인다. 올리는 쪽이 고해상도(`StorageResolution=1`)로 올리면 `config.json`의 `drtest.period`를 1로 두고, 그때는 지표에 남은 시각을 초 단위 그대로 찍는다. 발표 숫자의 원본은 DR 스크립트 로그다.
- 로그인이 만료되면 해당 칸이 "조회 안 됨"이 된다. `az login` 또는 AWS 로그인을 다시 하면 돌아온다.

## 설정 (`config.json`)

| 항목 | 뜻 |
|---|---|
| `service.host`, `service.path` | 사용자가 쓰는 주소와 헬스 경로 |
| `service.azure_ips` | DNS 응답이 이 주소면 Azure가 응답한 것으로 본다(Route 53 보조 레코드 값) |
| `aws.*` | 프로필 이름, 리전, 상태 확인 ID, 대상 그룹 이름 일부, RDS 이름, EKS 이름, 네임스페이스와 워크로드 |
| `azure.*` | 리소스 그룹, AKS·MySQL·App Gateway 이름, 네임스페이스와 워크로드 |
| `phase_labels` | 단계 버튼 이름 |

자원 이름이 바뀌면 여기만 고친다. `config.json`, `kube/`, `drwatch.sqlite3`는 저장소에 올라가지 않는다.

## 테스트

```
python -m unittest discover -s tests -t .
```

## 폴더

```
run.py              실행 파일
drwatch/judge.py    원본 값 → 칸의 글자와 색
drwatch/timeline.py 스냅샷 비교 → 시간표
drwatch/runs.py     RTO, 중앙값 계산
drwatch/probes.py   DNS 조회, 서비스 주소 호출
drwatch/aws.py azure.py kube.py   읽기 조회
drwatch/collector.py store.py server.py   수집, 저장, 웹 서버
web/                화면
docs/               설계 문서
```
