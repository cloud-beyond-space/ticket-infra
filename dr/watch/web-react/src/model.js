/* 서버가 주는 값(/api/state 등)을 화면이 그릴 모양으로 바꾼다. 화면 부품은 이 모양만 안다. */

export const PHASES = ["T0", "T1", "T2", "T3", "T4", "T5", "T6", "T7", "FB_START", "FB_END"];
export const fmtSec = (s) => (s === null || s === undefined ? "-" : `${Math.floor(s / 60)}분 ${String(s % 60).padStart(2, "0")}초`);
export const hms = (iso) => (iso ? iso.slice(11, 19) : "-");
const secs = (iso) => Date.parse(iso) / 1000;
const mmss = (s) => `${Math.floor(s / 60)}:${String(Math.round(s) % 60).padStart(2, "0")}`;
const tidy = (text) => (text || "").replaceAll(" · ", ", ");

const WAITING = { text: "수집 중", color: "gray", detail: "" };
const CELL_KEYS = ["r53", "alb", "eks_nodes", "eks_pods", "rds", "aks_nodes", "aks_pods", "mysql", "appgw"];

/* 아직 수집하지 않는 값. 수집기에 항목이 생기면 여기 대신 실제 값을 넣는다. */
export const NOT_COLLECTED = { vpn: "터널 상태", hc1: "-", hc2: "-", lag: "복제 지연", ro: "read_only" };

function dnsSide(svc) {
  if (svc.responder === "Azure") return "azure";
  if (svc.responder === "AWS" || svc.responder === "점검 페이지") return "aws";
  if (svc.detail.startsWith("DNS는 Azure")) return "azure";
  if (svc.detail.startsWith("DNS는 AWS")) return "aws";
  return null;
}

function cloudFront(svc, side) {
  if (side === "azure") return { text: "거치지 않음", color: "gray", detail: "DNS가 Azure를 가리킴" };
  if (side !== "aws") return { text: "판정 불가", color: "gray", detail: "" };
  if (svc.status === "ok") return { text: "통과", color: "green", detail: "AWS가 응답" };
  if (svc.responder === "점검 페이지") return { text: "점검 페이지", color: "red", detail: "CloudFront가 응답" };
  if (svc.responder === "응답 없음") return { text: "응답 없음", color: "red", detail: "" };
  return { text: "오류 응답", color: "red", detail: "AWS가 응답" };
}

export function metric(snapshot, name) {
  const metrics = (snapshot.drtest && snapshot.drtest.metrics) || {};
  for (const [key, v] of Object.entries(metrics)) if (key === name || key.startsWith(name + " [")) return v.value;
  return null;
}

/* 파드 이름은 길다(backend-7d9f8c6b5-x2kq4). 앱 이름과 끝 다섯 글자만 보여 준다. */
const shortPod = (pod) => (pod.app && pod.name.startsWith(pod.app + "-") ? `${pod.app}-${pod.name.slice(-5)}` : pod.name);
const podState = (pod) => (pod.ready ? { state: "run", label: "Running" }
  : { state: "wait", label: pod.phase === "Pending" ? "만드는 중" : pod.phase });

const PER_BOX = 2;

function workerBox(node, pods, rank, index) {
  const mine = pods.filter((p) => p.node === node.name);
  return {
    title: `Worker ${String(index + 1).padStart(2, "0")}`,
    status: node.ready ? "Ready" : "NotReady", color: node.ready ? "green" : "red",
    pods: mine.slice(0, PER_BOX).map((p) => ({ name: shortPod(p), ...podState(p), order: rank.get(p.name) || 0 })),
    more: Math.max(0, mine.length - PER_BOX),
  };
}

/* 구성도에는 쪽마다 Worker 상자가 둘 있다. 노드가 더 많으면 앞의 둘만 그린다(요약 칸의 숫자는 전체다). */
function workers(detail, emptyText, since, missing = "노드별 파드는 조회 안 됨") {
  if (!detail) return [{ ghost: missing }, { ghost: missing }];
  const nodes = detail.nodes.filter((n) => n.mode !== "system")
    .sort((a, b) => (a.zone + a.name).localeCompare(b.zone + b.name));
  const rank = new Map(orderRows(detail, since, 99).map((r) => [r.full, since ? r.n : 0]));
  return [0, 1].map((i) => (nodes[i] ? workerBox(nodes[i], detail.pods, rank, i) : { ghost: emptyText }));
}

/* 만들어진 순서. 회차가 진행 중이면 회차 시작 뒤에 생긴 파드만 센다. */
function orderRows(detail, since, limit = 4) {
  const pods = detail.pods.filter((p) => p.created && (!since || p.created >= since))
    .sort((a, b) => a.created.localeCompare(b.created) || a.name.localeCompare(b.name));
  return pods.slice(0, limit).map((p, i) => ({
    n: i + 1, full: p.name, name: shortPod(p), created: `생성 ${hms(p.created)}`,
    ready: p.ready && p.ready_at ? `Ready +${mmss(Math.max(0, secs(p.ready_at) - secs(p.created)))}` : podState(p).label,
    tone: p.ready ? "g" : "y",
  }));
}

function order(detail, since, missing = "파드 목록은 조회 안 됨") {
  if (!detail) return { rows: [], empty: missing };
  return { rows: orderRows(detail, since), empty: since ? "이번 회차에서 새로 만들어진 파드 없음" : "파드 없음" };
}

export function computeRun(run) {
  const gap = (a, b) => (run.phases[a] && run.phases[b] ? Math.round(secs(run.phases[b].ts) - secs(run.phases[a].ts)) : null);
  return { total: gap("T0", "T6"), tech: gap("T2", "T6"), fb: gap("FB_START", "FB_END") };
}

function phaseRows(run, labels) {
  const hit = PHASES.filter((p) => run && run.phases[p]);
  const last = hit.length ? hit.reduce((a, b) => (run.phases[b].ts >= run.phases[a].ts ? b : a)) : null;
  return PHASES.map((key) => {
    const mark = run && run.phases[key];
    const base = run && run.phases[key.startsWith("FB") ? "FB_START" : "T0"];
    return {
      key, label: labels[key] || key, time: mark ? hms(mark.ts) : "-", source: mark ? mark.source : "",
      elapsed: mark && base ? `+${mmss(Math.max(0, secs(mark.ts) - secs(base.ts)))}` : "",
      hit: !!mark, now: key === last,
    };
  });
}

/* 구성도 칸에 얹는 운영 지표. 키 → 카드 */
export const opsMap = (snap) => Object.fromEntries(((snap && snap.ops) || []).map((c) => [c.key, c]));

/* 전에는 '예정'으로 비워 두던 자리(VPN, 교차 헬스 체크, 복제 지연, read_only)에 넣을 값 */
export function planFrom(snap, cells) {
  const ops = opsMap(snap);
  const pre = snap && snap.drcheck.precheck.groups["0"];
  const item = (group, name) => (group ? group.items.find((i) => i.name === name) : null);
  const vpn = item(pre, "VPN");
  const cross = ops.cross_fail, back = ops.aks_to_eks;
  const lag = ops.repl_lag, hb = ops.hb_age;
  const known = (c) => c && c.value !== null && c.value !== undefined;
  return {
    vpn: vpn ? vpn.detail : "터널 조회 안 됨",
    // 평소에는 AKS backend가 0개라 EKS → AKS 실패가 정상이다. 그때는 '예상됨'으로 적는다
    hc1: known(cross) ? (cross.expected ? "예상된 실패" : cross.value > 0 ? "실패" : "정상") : "조회 안 됨",
    hc2: back ? back.text : "조회 안 됨",
    lag: `복제 지연 ${known(lag) ? lag.text : "조회 안 됨"}${known(hb) ? `, heartbeat ${hb.text}` : ""}`,
    ro: cells.mysql.text === "복제본" ? "read_only ON" : cells.mysql.text === "승격" ? "read_only OFF" : "read_only 조회 안 됨",
  };
}

/* state: /api/state, events: /api/events, lastRun: 진행 중인 회차가 없을 때 보여 줄 가장 최근 회차 */
export function fromServer(state, events, lastRun) {
  const snap = state.snapshot;
  const svc = snap ? snap.service : { text: "수집 중", color: "gray", responder: "-", detail: "", status: "unknown", ips: [] };
  const side = dnsSide(svc);
  const ok = svc.status === "ok", bad = svc.status === "bad";
  const cells = {};
  for (const key of CELL_KEYS) cells[key] = snap ? { ...snap.cells[key], detail: tidy(snap.cells[key].detail) } : WAITING;
  const run = state.active_run || lastRun || null;
  const since = state.active_run ? state.active_run.started : null;
  const kube = (snap && snap.kube) || {};
  const [a1, a2] = workers(kube.aws, "노드 없음", since);
  // AKS를 아직 안 만들었으면 "조회 안 됨"이 아니라 "없음"이다.
  const noAks = cells.aks_nodes.text === "없음" ? "AKS 없음" : undefined;
  const [z1, z2] = workers(kube.azure, "전환하면 생긴다", since, noAks);
  const replica = snap ? metric(snap, "ReplicaRunning") : null;
  const drphase = snap ? metric(snap, "DRPhase") : null;
  const rto = run ? computeRun(run) : { total: null, tech: null, fb: null };
  return {
    host: state.host,
    user: { text: svc.text, color: svc.color, detail: tidy(svc.detail) },
    service: { text: svc.text, color: svc.color, responder: svc.responder,
      meta: `/healthz  ${tidy(svc.detail)}${svc.ips && svc.ips.length ? `   DNS ${svc.ips[0]}` : ""}` },
    dns: { side, ip: svc.ips && svc.ips[0] },
    path: { aws: side === "aws" ? (ok ? "flow" : bad ? "broken" : "") : "", azure: side === "azure" ? (ok ? "flow" : bad ? "broken" : "") : "" },
    cf: cloudFront(svc, side),
    cells, replica: replica === null ? null : (replica >= 1 ? 1 : 0),
    workers: { a1, a2, z1, z2 },
    orderA: order(kube.aws, since), orderZ: order(kube.azure, since, noAks),
    plan: snap ? planFrom(snap, cells) : NOT_COLLECTED, ops: opsMap(snap), snap, active: !!state.active_run,
    runTitle: run ? `${run.strategy} ${run.n}회차${state.active_run ? "" : " (끝남)"}` : "진행 중인 회차 없음",
    drphase: drphase === null ? "DRPhase 지표 없음" : `DRPhase ${Math.round(drphase)}`,
    phases: phaseRows(run, state.phase_labels || {}), rto,
    events: (events || []).slice(0, 5).map((e) => ({ id: e.id, time: hms(e.ts), label: e.label, old: e.old, next: e.new })),
  };
}
