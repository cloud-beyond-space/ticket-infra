# MySQL 장기 보관 백업 복구 시험 결과

- 시험일: 2026-12-24 (시각은 모두 한국 시간)
- 환경: dev, Azure Korea Central
- 결과: **성공.** 백업 파일로 복구한 DB가 dev DB와 모두 일치했다

## 1. 시험한 것

장기 보관 백업(주간 덤프, 5년 보관)이 만들어지고, 그 파일만으로 DB를 되살릴 수 있는지 확인했다.

```
dev MySQL → 덤프 → Blob(mysql-longterm-data) → 다운로드 → 임시 MySQL에 복구 → dev MySQL과 비교
```

임시 MySQL은 AKS Pod 안에서만 실행했고 시험 뒤 삭제했다. dev DB에는 조회만 했다.

## 2. 결과

| 단계 | 확인한 내용 | 결과 |
| --- | --- | --- |
| 백업 | CronJob을 수동으로 한 번 실행. 덤프가 끝까지 만들어짐 | 성공 |
| 업로드 | 원본과 Blob 파일의 크기가 같음(1,166,899 bytes) | 성공 |
| 다운로드 | 받은 파일의 크기가 같고 압축이 손상되지 않음 | 성공 |
| 복구 | 임시 MySQL에 오류 없이 들어감. 4초 | 성공 |
| 구조 비교 | 테이블 15개, 외래키 14개, 인덱스 42개의 이름이 같음 | 일치 |
| 데이터 비교 | 15개 테이블의 행 수와 체크섬이 같음 | 일치 |

- 백업 파일: `ticketing-20261224T082422Z.sql.gz` (17:24 생성. 파일 이름의 시각은 UTC)
- 복구 시험: 17:26:37 ~ 17:27:04. 다운로드, 복구, 비교를 합쳐 27초
- MySQL 버전: dev 8.4.11, 임시 8.4.13
- 뷰, 트리거, 프로시저, 이벤트는 dev DB에 없어서 비교할 것이 없었다

### 테이블별 행 수

| 테이블 | dev | 복구 | 체크섬 |
| --- | ---: | ---: | --- |
| banner_translations | 48 | 48 | 일치 |
| banners | 16 | 16 | 일치 |
| flyway_schema_history | 6 | 6 | 일치 |
| grades | 178 | 178 | 일치 |
| notice_translations | 60 | 60 | 일치 |
| notices | 20 | 20 | 일치 |
| performances | 262 | 262 | 일치 |
| reservation_seats | 35,758 | 35,758 | 일치 |
| reservations | 29,122 | 29,122 | 일치 |
| seats | 39,308 | 39,308 | 일치 |
| show_translations | 204 | 204 | 일치 |
| shows | 68 | 68 | 일치 |
| spring_session | 410 | 410 | 일치 |
| spring_session_attributes | 4 | 4 | 일치 |
| users | 46 | 46 | 일치 |

## 3. 시험하지 않은 것

- 일요일 03:00 자동 실행. 첫 실행은 2026-12-27이다
- 복구한 DB에 앱을 연결해 예매까지 해 보는 것
- Azure MySQL 새 서버로 복구하는 것
- MySQL 자동 백업(7일)의 특정 시점 복구
- 30일이 지나 Cold 등급으로 옮겨진 파일의 복구

복구 4초는 지금 dev 데이터 크기에서 잰 값이다. 데이터가 늘면 더 걸리고, 서버를 새로 만드는 시간은 들어 있지 않다.

## 4. 실제로 복구할 때 주의할 점

- **운영 중인 DB에 바로 넣지 않는다.** 덤프에 기존 테이블을 지우고 다시 만드는 명령이 들어 있어 `ticketing` DB를 덮어쓴다. 새 서버에 복구해 확인한 뒤 옮긴다
- **DB 계정은 백업에 없다.** `ticketing` DB만 덤프하므로 앱 계정과 권한은 새 서버에 따로 만든다
- **최근 7일 안의 시점이면 자동 백업을 먼저 쓴다.** 주간 덤프는 덤프한 시점으로만 돌아갈 수 있다

## 5. 다시 시험하는 방법

`azure/core/modules/data/scripts/mysql-longterm-data-restore-test.yaml`을 쓴다. CronJob(`mysql-longterm-data-cronjob.yaml`)이 먼저 배포돼 있어야 한다.

1. YAML의 `BACKUP_FILE`을 시험할 파일 이름으로 바꾼다
2. 실행하고 결과를 본다

   ```bash
   cd azure/core/modules/data/scripts
   kubectl apply -f mysql-longterm-data-restore-test.yaml
   kubectl -n ticketing wait --for=condition=complete job/mysql-longterm-data-restore-test --timeout=30m
   kubectl -n ticketing logs job/mysql-longterm-data-restore-test -c restore
   ```

3. 마지막 줄이 `결과: 모두 일치`면 성공이다. 백업 뒤에 데이터가 바뀐 테이블은 `DIFF`로 나온다
4. 정리한다. 임시 MySQL도 같이 삭제된다

   ```bash
   kubectl -n ticketing delete job mysql-longterm-data-restore-test
   ```
