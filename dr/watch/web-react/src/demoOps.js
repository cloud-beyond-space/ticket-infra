/* 운영, DR 흐름 탭의 예시 데이터. 시연 화면의 예시 단계(0 정상, 1 장애, 2 전환 중, 3 Azure 운영, 4 복귀)와 같이 넘어간다. */
import { demoView } from "./demo.js";

const iso = (secAgo) => new Date(Date.now() - secAgo * 1000).toISOString().slice(0, 19) + "Z";
const card = (key, name, basis, why, text, color, detail, value, extra = {}) => ({ key, name, basis, why, text, color, detail, value, ...extra });
const item = (name, status, detail) => ({ name, status, detail });
const grp = (status, detail, items) => ({ conclusion: item("결론", status, detail), items });
const DR = (n) => `DR 판단 ${n}번`, MON = (n) => `모니터링 확인 순서 ${n}번`;

function opsCards(down, azure) {
  const bad = down && !azure;
  const hc = bad ? { origin: "비정상", switch: "정상", gate: "비정상" } : azure ? { origin: "비정상", switch: "비정상", gate: "비정상" } : { origin: "정상", switch: "정상", gate: "정상" };
  return [
    card("svc_ms", "서비스 응답", DR(1), "외부에서 직접 호출한 결과. 사용자 영향의 가장 빠른 신호", bad ? "조회 안 됨" : azure ? "63ms" : "48ms", bad ? "gray" : "plain", bad ? "시간 초과" : "응답 코드 200", bad ? null : 48),
    card("r53_pct", "Route 53 정상 비율", DR(1), "서울 밖 여러 곳에서 본 서비스 상태. 리전 장애 경보의 원본", down ? "0%" : "100%", down ? "red" : "green", down ? "체커 0/16 성공" : "체커 16/16 성공", down ? 0 : 100),
    card("r53_checks", "Origin · Switch · Gate", MON(2), "외부 쓰기 경로와 전환 허용 조건을 구분한다", "", down ? "yellow" : "green", "HealthCheckStatus 최솟값, 1분", null, { states: hc }),
    card("cf_5xx", "CloudFront 오류율", MON(1), "영향 규모. 서울이 죽어도 보이는 값. 요청 수와 같이 본다", bad ? "96.4% (요청 310)" : "0% (요청 412)", "plain", bad ? "5xx 96.4%, 4xx 0%, 최근 5분 요청 310건" : "5xx 0%, 4xx 0.2%, 최근 5분 요청 412건", bad ? 96.4 : 0),
    card("alb_5xx_pct", "로드밸런서 5xx", MON(1), "ELB 5xx와 Target 5xx를 나눠 본다. 요청이 적으면 한 건도 비율이 크다", down ? "조회 안 됨" : "0.0% (0/412)", down ? "gray" : "plain", down ? "요청 지표 없음" : "최근 5분 요청 412건, ELB 5xx 0건, Target 5xx 0건", down ? null : 0),
    card("alb_p95", "로드밸런서 p95", MON(1), "대상 응답 시간의 추세를 본다", down ? "조회 안 됨" : "65ms", down ? "gray" : "plain", down ? "지표 없음" : "TargetResponseTime p95, 1분", down ? null : 65),
    azure ? card("cross_fail", "EKS → AKS 실패", MON(3), "반대 방향 결과와 비교해 한쪽 경로 문제를 좁힌다", "조회 안 됨", "gray", "지표 없음", null)
      : card("cross_fail", "EKS → AKS 실패", MON(3), "반대 방향 결과와 비교해 한쪽 경로 문제를 좁힌다", "5회 (예상됨)", "plain", "AKS backend 목표가 0개라 평소에는 실패가 예상된다", 5, { expected: true }),
    card("aks_to_eks", "AKS → EKS", MON(3), "Azure에서 본 AWS 응답. 서울 밖에서 본 또 하나의 눈", down ? "실패" : "정상", down ? "red" : "green", down ? "healthz 실패 0, readyz 실패 0. 기준: probe_success 0이면 실패(Azure 경보)" : "healthz 성공 200, readyz 성공 200. 기준: probe_success 0이면 실패(Azure 경보)", down ? 0 : 1),
    card("restarts", "EKS 파드 재시작", MON(4), "Running만으로 요청 처리 여부를 판정하지 않는다. 배포·앱 문제면 롤백", "0회", "plain", "Ready 아님 0/4, 재시작한 파드 없음", 0),
    card("cert_days", "인증서 남은 기간", DR(2), "만료는 DR이 아니라 원복 대상", "71일", "plain", "기준: 만료면 실패(판단 2번)", 71),
    card("rds_cpu", "RDS CPU", MON(5), "DB 연결 오류와 DB 자체 문제를 대조한다. DB 과부하면 AWS 안에서 해결", "12%", "green", "경보 ticket-example-alarm-rds-cpu: 정상", 12),
    card("rds_conn", "RDS 연결 수", MON(5), "DB 연결 오류와 DB 자체 문제를 대조한다. DB 과부하면 AWS 안에서 해결", "18개", "green", "경보 ticket-example-alarm-rds-conn: 정상", 18),
    card("repl_lag", "복제 지연", DR(5), "지금 넘어가면 잃는 데이터 양 (RPO)", azure ? "조회 안 됨" : "1초", azure ? "gray" : "green", azure ? "지표 없음(감시 작업 확인)" : "기준 30초 이하(사전 점검)", azure ? null : 1),
    card("hb_age", "heartbeat 나이", DR(5), "Azure에 마지막으로 도착한 쓰기 시각 (RPO)", azure ? "조회 안 됨" : "2초", azure ? "gray" : "green", azure ? "지표 없음(감시 작업 확인)" : "기준 60초 이하(사전 점검)", azure ? null : 2),
  ];
}

const PRECHECK_OK = grp("OK", "훈련 시작 가능 [warm]", [
  item("Route53 AWS", "OK", "정상 100%"), item("Route53 Azure", "OK", "비정상 = 대기 중 (정상 0%)"),
  item("복제 상태", "OK", "정상, 지연 1초"), item("heartbeat", "OK", "2초 전 기록까지 Azure에 있음"),
  item("VPN", "OK", "터널 UP 2개"), item("AKS", "OK", "노드 Ready 2 (웜 최소 구성)"),
  item("스위치", "OK", "ALLOW"), item("감시 작업", "OK", "동작 중")]);
const PRECHECK_DOWN = grp("FAIL", "FAIL 항목을 고친 뒤 다시 점검", [
  item("Route53 AWS", "FAIL", "비정상 (정상 0%)"), item("Route53 Azure", "OK", "비정상 = 대기 중 (정상 0%)"),
  item("복제 상태", "OK", "정상, 지연 1초"), item("heartbeat", "OK", "2초 전 기록까지 Azure에 있음"),
  item("VPN", "OK", "터널 UP 2개"), item("AKS", "OK", "노드 Ready 2 (웜 최소 구성)"),
  item("스위치", "OK", "ALLOW"), item("감시 작업", "OK", "동작 중")]);

const JUDGE = (deadline) => ({
  1: grp("FAIL", "실제 사용자 장애 (서울 밖 여러 곳에서 실패)", [item("Route53 AWS", "FAIL", "검사 지점 대부분 실패 (정상 0%)"),
    item("외부 직접 호출", "FAIL", "000 (5xx 또는 000=연결 불가)"), item("Azure 쪽 감시", "FAIL", "Azure에서 본 AWS 응답 실패"),
    item("테스트 예매", "SKIP", "TEST_BOOKING_CMD 미설정 (브라우저로 직접 확인)")]),
  2: grp("OK", "직전 배포·변경 없음", [item("최근 배포", "OK", "최근 30분 안에 새 ReplicaSet 없음"),
    item("인프라 변경", "OK", "CloudTrail 쓰기 이벤트 없음"), item("인증서", "OK", "만료까지 71일")]),
  3: grp("FAIL", "리전 단위 (두 AZ 모두 실패)", [item("노드 2a", "FAIL", "Ready 0/1"), item("노드 2c", "FAIL", "Ready 0/1"),
    item("VPC DNS", "FAIL", "두 AZ 모두 5회 실패"), item("ALB", "FAIL", "000")]),
  4: grp("FAIL", "HA·재시작으로 복구 안 됨", [item("RDS 이벤트", "INFO", "최근 60분 장애조치 이벤트 없음"), item("재시작 뒤 응답", "FAIL", "000")]),
  5: grp("OK", "선언 가능 [warm]", [item("Azure 입구", "OK", "App Gateway 502 (입구는 살아 있음, 앱은 승격 뒤에 올린다)"),
    item("AKS", "OK", "노드 Ready 2, 실행 중 파드 2"), item("Azure MySQL", "OK", "Ready"), item("복제", "OK", "정상, 지연 1초")]),
  6: deadline ? grp("FAIL", "선언 마감 도달 → DR 선언 판단 (사람)", [item("장애 시작", "INFO", "05:10:00 (경과 5분)"), item("자연 복구", "FAIL", "계속 실패 (000)")])
    : grp("WARN", "대기 (3분 남음). 1분마다 다시 확인", [item("장애 시작", "INFO", "05:10:00 (경과 2분)"), item("자연 복구", "FAIL", "계속 실패 (000)")]),
});
const POS = {
  none: { key: "none", text: "판단 결과 없음", color: "gray", at: null },
  wait: { key: "wait", text: "리전 단위 의심. 선언 마감까지 대기하면서 1분마다 다시 확인", color: "yellow", at: "6" },
  declare: { key: "declare", text: "리전 단위 + 선언 마감 도달 + Azure 준비 완료. DR 선언 판단(사람)", color: "red", at: "6" },
};
const STEPS = [["declare", "DR 선언", true], ["fence", "EKS 앱 0 (AWS 쓰기 차단)", false], ["promote_azure", "Azure DB 승격", true],
  ["smoke1", "1차 점검 확인", false], ["fb_start", "복귀 승인", true], ["fb_maint", "점검 시작", false], ["promote_rds", "RDS 승격", true],
  ["fb_inject_release", "장애 주입 해제", false], ["fb_switch", "스위치 ALLOW", false], ["fb_cleanup", "정리", false]].map(([step, name, major]) => ({ step, name, major }));
const ALARM = { name: "ticket-example-alarm-region-down", region: "us-east-1", state: "ALARM", reason: "HealthCheckStatus 최솟값이 1보다 작다 (1분 1회)" };

function series(base, wobble, drop) {
  const out = [];
  for (let i = 59; i >= 0; i -= 1) out.push([iso(i * 60), drop && i < 6 ? drop : base + Math.round(Math.sin(i / 3) * wobble)]);
  return out;
}

export function demoOps(stage, ackedAt) {
  const down = stage === 1 || stage === 2 || stage === 3, azure = stage === 3;
  const judging = stage === 1 || stage === 2;
  const firing = down ? [{ ...ALARM, since: iso(240) }] : [];
  const pending = stage === 2 ? { id: "demo-promote_azure", step: "promote_azure", name: "Azure DB 승격", major: true, irreversible: true,
    label: "Azure 승격(read_only OFF)과 backend 증설을 진행할까?", script: "failover.sh", strategy: "warm", asked_at: iso(75), target_min: 2 } : null;
  const snap = {
    cells: demoView(stage).cells,
    ops: opsCards(down, azure),
    suspect: judging ? { on: true, reason: "경보 1개가 울림" } : { on: false, reason: "" },
    alarms: { list: [{ ...ALARM, state: down ? "ALARM" : "OK", since: iso(240) }], firing, error: null, streak: stage === 1 || stage === 2 ? 48 : 0 },
    drcheck: { configured: true, manual: false, judge_on: judging,
      precheck: { groups: { 0: down && !azure ? PRECHECK_DOWN : PRECHECK_OK }, errors: [], error: null, at: iso(120) },
      judge: { groups: judging ? JUDGE(stage === 2) : {}, errors: [], error: null, at: judging ? iso(20) : null },
      position: judging ? (stage === 2 ? POS.declare : POS.wait) : POS.none },
    inject: { count: down && !azure ? 7 : 0, total: 7, configured: true, error: null },
    approval: { pending, targets: { declare: 1, promote_azure: 2, fb_start: 5, promote_rds: 2 }, steps: STEPS },
  };
  const samples = { svc_ms: series(48, 6, down && !azure ? null : 0), r53_pct: series(100, 0, down ? 0.001 : 0), cf_5xx: series(0, 0, down && !azure ? 96 : 0),
    rds_cpu: series(12, 3), rds_conn: series(18, 2), repl_lag: series(1, 1), hb_age: series(2, 1) };
  const alerts = stage === 1 ? [{ id: 1, ts: iso(240), name: ALARM.name, region: ALARM.region, reason: ALARM.reason, acked_at: ackedAt || null }] : [];
  return { snap, samples, alerts };
}
