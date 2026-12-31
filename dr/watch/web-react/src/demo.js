/* 예시 데이터. 주소 끝에 ?demo 를 붙이면 클라우드 없이 훈련 한 회차(정상 → 장애 → 전환 → 복구)를 넘겨 볼 수 있다. */
import { fmtSec } from "./model.js";

const HOST = "ticket.example.com";
const IP = { aws: "203.0.113.10", azure: "198.51.100.20" };
const PH = [["T0", "T0 주입", 0], ["T1", "T1 감지", 42], ["T2", "T2 선언", 130], ["T3", "T3", 185], ["T4", "T4", 330],
  ["T5", "T5 전환", 440], ["T6", "T6 복구", 525], ["T7", "T7 기능", 610], ["FB_START", "페일백 시작", 1800], ["FB_END", "페일백 끝", 2550]];
const BASE = 5 * 3600 + 10 * 60;
const clock = (s) => { s += BASE; return [s / 3600, s / 60 % 60, s % 60].map((v) => String(Math.floor(v)).padStart(2, "0")).join(":"); };
const cell = (text, color, detail = "") => ({ text, color, detail });

const AWS_OK = { r53: cell("정상", "green", "체커 16/16 성공"), alb: cell("4/4", "green", "healthy/전체"), eks_nodes: cell("2/2", "green"),
  eks_pods: cell("4/4", "green", "backend 2/2, frontend 2/2"), rds: cell("살아 있음", "green", "available") };
const AWS_DOWN = { r53: cell("비정상", "red", "체커 0/16 성공"), alb: cell("0/4", "red", "healthy/전체"), eks_nodes: cell("2/2", "green"),
  eks_pods: cell("0/4", "red", "backend 0/0, frontend 0/0"), rds: cell("살아 있음", "green", "available") };
const AZ_WARM = { aks_nodes: cell("2/2", "green"), aks_pods: cell("2/2", "green", "backend 1/1, frontend 1/1"),
  mysql: cell("복제본", "yellow", "복제 실행 중"), appgw: cell("정상", "green", "백엔드 2/2 Healthy") };
const AZ_UP = (pods, gw) => ({ aks_nodes: cell("3/3", "green"), aks_pods: pods,
  mysql: cell("승격", "green", "복제 멈춤(ReplicaRunning 0)"), appgw: gw });
const CF = { pass: cell("통과", "green", "200, AWS가 응답"), page: cell("점검 페이지", "red", "503, CloudFront가 응답"),
  skip: cell("거치지 않음", "gray", "DNS가 Azure를 가리킴") };

const OLD = "훈련 전부터 실행 중";
const row = (n, name, created, ready = "", tone = "") => ({ n, name, created, ready, tone });
const ORD_A = [row(1, "backend-1", OLD), row(2, "frontend-1", OLD), row(3, "backend-2", OLD), row(4, "frontend-2", OLD)];
const ORD_Z = [row(1, "backend-1", OLD), row(2, "frontend-1", OLD)];
const pod = (name, state, order = 0) => ({ name, state, order, label: { run: "Running", wait: "만드는 중", none: "없음" }[state] });
const worker = (n, pods) => ({ title: `Worker 0${n}`, status: "Ready", color: "green", pods, more: 0 });
const awsWorkers = (state, numbered) => ({
  a1: worker(1, [pod("frontend-1", state, numbered ? 3 : 0), pod("backend-1", state, numbered ? 1 : 0)]),
  a2: worker(2, [pod("frontend-2", state, numbered ? 4 : 0), pod("backend-2", state, numbered ? 2 : 0)]),
});
const Z1 = worker(1, [pod("frontend-1", "run"), pod("backend-1", "run")]);
const Z2_NONE = { ghost: "전환하면 생긴다" };
const ev = (time, label, old, next) => ({ id: time + label, time, label, old, next });
const PLAN_OK = { vpn: "터널 UP 2/2", hc1: "정상", hc2: "정상", lag: "복제 지연 1초", ro: "read_only ON" };
const PLAN_DOWN = { vpn: "터널 UP 2/2", hc1: "정상", hc2: "실패", lag: "복제 지연 1초", ro: "read_only ON" };
const PLAN_UP = { vpn: "터널 UP 2/2", hc1: "정상", hc2: "실패", lag: "복제 지연 측정 안 함", ro: "read_only OFF" };

const STAGES = [
  { name: "정상", side: "aws", up: true, timing: "200, 48ms", cf: CF.pass, cells: { ...AWS_OK, ...AZ_WARM }, replica: 1, done: 0, phase: null,
    workers: { ...awsWorkers("run"), z1: Z1, z2: Z2_NONE }, plan: PLAN_OK,
    orderA: ORD_A, orderZ: ORD_Z, events: [] },
  { name: "AWS 장애", side: "aws", up: false, timing: "503, 31ms", cf: CF.page, cells: { ...AWS_DOWN, ...AZ_WARM }, replica: 1, done: 2, phase: 1,
    workers: { ...awsWorkers("none"), z1: Z1, z2: Z2_NONE }, plan: PLAN_DOWN,
    orderA: [], orderZ: ORD_Z,
    events: [ev("05:10:42", "단계", "T0", "T1 (자동)"), ev("05:10:35", "Route 53 헬스", "정상", "비정상"), ev("05:10:20", "ALB 대상", "4/4", "0/4"),
      ev("05:10:15", "서비스 헬스", "정상 (AWS)", "비정상 (점검 페이지)"), ev("05:10:05", "AWS 앱 파드", "4/4", "0/4")] },
  { name: "Azure 전환 중", side: "aws", up: false, timing: "503, 29ms", cf: CF.page,
    cells: { ...AWS_DOWN, ...AZ_UP(cell("3/4", "yellow", "backend 2/2, frontend 1/2"), cell("대기", "gray", "백엔드 3/4 Healthy")) },
    replica: 0, done: 5, phase: 4,
    workers: { ...awsWorkers("none"), z1: Z1, z2: worker(2, [pod("frontend-2", "wait", 4), pod("backend-2", "run", 3)]) }, plan: PLAN_UP,
    orderA: [], orderZ: [...ORD_Z, row(3, "backend-2", "생성 05:14:48", "Ready +0:41", "g"), row(4, "frontend-2", "생성 05:14:49", "컨테이너 만드는 중", "y")],
    events: [ev("05:15:30", "단계", "T3", "T4 (자동)"), ev("05:15:29", "Azure 앱 파드", "2/4", "3/4"), ev("05:14:50", "App Gateway", "정상", "대기"),
      ev("05:14:40", "AKS 노드", "2/3", "3/3"), ev("05:13:05", "Azure MySQL", "복제본", "승격")] },
  { name: "Azure 운영", side: "azure", up: true, timing: "200, 63ms", cf: CF.skip,
    cells: { ...AWS_DOWN, ...AZ_UP(cell("4/4", "green", "backend 2/2, frontend 2/2"), cell("정상", "green", "백엔드 4/4 Healthy")) },
    replica: 0, done: 8, phase: 7,
    workers: { ...awsWorkers("none"), z1: Z1, z2: worker(2, [pod("frontend-2", "run", 4), pod("backend-2", "run", 3)]) }, plan: PLAN_UP,
    orderA: [], orderZ: [...ORD_Z, row(3, "backend-2", "생성 05:14:48", "Ready +0:41", "g"), row(4, "frontend-2", "생성 05:14:49", "Ready +1:12", "g")],
    events: [ev("05:20:10", "단계", "T6", "T7 (자동)"), ev("05:18:45", "서비스 헬스", "비정상 (점검 페이지)", "정상 (Azure)"),
      ev("05:17:05", "App Gateway", "대기", "정상"), ev("05:16:01", "Azure 앱 파드", "3/4", "4/4"), ev("05:15:30", "단계", "T3", "T4 (자동)")] },
  { name: "복구(페일백)", side: "aws", up: true, timing: "200, 51ms", cf: CF.pass, cells: { ...AWS_OK, ...AZ_WARM }, replica: 1, done: 10, phase: 7,
    workers: { ...awsWorkers("run", true), z1: Z1, z2: Z2_NONE }, plan: { ...PLAN_OK, lag: "복제 지연 3초" },
    orderA: [row(1, "backend-1", "생성 05:47:20", "Ready +0:38", "g"), row(2, "backend-2", "생성 05:47:20", "Ready +0:44", "g"),
      row(3, "frontend-1", "생성 05:47:21", "Ready +0:49", "g"), row(4, "frontend-2", "생성 05:47:21", "Ready +0:52", "g")], orderZ: ORD_Z,
    events: [ev("05:52:30", "서비스 헬스", "정상 (Azure)", "정상 (AWS)"), ev("05:51:40", "Azure MySQL", "승격", "복제본"),
      ev("05:50:55", "Route 53 헬스", "비정상", "정상"), ev("05:49:30", "ALB 대상", "0/4", "4/4"), ev("05:48:13", "AWS 앱 파드", "0/4", "4/4")] },
];

export const STAGE_NAMES = STAGES.map((s) => s.name);

export function demoView(i) {
  const s = STAGES[i];
  const text = s.up ? "정상" : "비정상", color = s.up ? "green" : "red";
  const responder = s.up ? (s.side === "aws" ? "AWS" : "Azure") : "점검 페이지";
  const flow = s.up ? "flow" : "broken";
  const phases = PH.map(([key, label, sec], n) => {
    const hit = n < s.done, base = key.startsWith("FB") ? PH[8][2] : 0;
    return { key, label, time: hit ? clock(sec) : "-", source: hit ? (key.startsWith("FB") ? "수동" : "자동") : "",
      elapsed: hit ? `+${Math.floor((sec - base) / 60)}:${String((sec - base) % 60).padStart(2, "0")}` : "", hit, now: n === s.done - 1 };
  });
  return {
    host: HOST,
    user: { text, color, detail: s.timing },
    service: { text, color, responder, meta: `/healthz  ${s.timing}   DNS ${IP[s.side]}` },
    dns: { side: s.side, ip: IP[s.side] },
    path: { aws: s.side === "aws" ? flow : "", azure: s.side === "azure" ? flow : "" },
    cf: s.cf, cells: s.cells, replica: s.replica, workers: s.workers,
    orderA: { rows: s.orderA, empty: "파드 없음 (목표 0으로 내림)" }, orderZ: { rows: s.orderZ, empty: "파드 없음" },
    plan: s.plan, runTitle: "웜 3회차",
    drphase: s.phase === null ? "DRPhase 지표 없음" : `DRPhase ${s.phase}`,
    phases, rto: { total: s.done >= 7 ? PH[6][2] - PH[0][2] : null, tech: s.done >= 7 ? PH[6][2] - PH[2][2] : null,
      fb: s.done >= 10 ? PH[9][2] - PH[8][2] : null },
    events: s.events,
  };
}
export { fmtSec };
