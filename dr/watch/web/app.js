const $ = (id) => document.getElementById(id);
const CELLS = {
  aws: [["r53", "Route 53 헬스"], ["alb", "ALB 대상"], ["eks_nodes", "EKS 노드"], ["eks_pods", "앱 파드"], ["rds", "RDS"]],
  azure: [["aks_nodes", "AKS 노드"], ["aks_pods", "앱 파드"], ["mysql", "MySQL"], ["appgw", "App Gateway"]],
};
let state = null, lastOk = Date.now(), shown = {};

function el(tag, attrs = {}, ...kids) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (k === "onclick" || k === "onchange") e[k] = v; else if (v !== null && v !== undefined) e.setAttribute(k, v);
  }
  for (const kid of kids) e.append(kid);
  return e;
}
const fmtSec = (s) => s === null || s === undefined ? "-" : `${Math.floor(s / 60)}분 ${String(s % 60).padStart(2, "0")}초`;
const hms = (iso) => iso ? iso.slice(11, 19) : "-";

async function api(path, method = "GET", body) {
  const r = await fetch(path, { method, headers: { "X-DRWatch": "1", "Content-Type": "application/json" },
    body: body ? JSON.stringify(body) : undefined });
  const data = await r.json();
  if (!r.ok) alert(data.error || "실패");
  return data;
}

function buildCells() {
  for (const [side, list] of Object.entries(CELLS)) {
    const box = $(`${side}-cells`);
    for (const [key, name] of list) {
      box.append(el("div", { class: "cell gray", id: `cell-${key}` },
        el("span", { class: "name" }, name), el("span", { class: "dot" }), el("span", { class: "val" }, "수집 중")));
    }
  }
}

function renderDemo() {
  const s = state.snapshot;
  if (!s) return;
  const svc = s.service;
  $("service").className = svc.color;
  $("svc-text").textContent = svc.text;
  $("svc-responder").textContent = svc.responder;
  $("svc-detail").textContent = `${state.host}  ${svc.detail}` + (svc.ips.length ? `  ·  DNS ${svc.ips[0]}` : "");
  for (const [key, c] of Object.entries(s.cells)) {
    const row = $(`cell-${key}`);
    if (!row) continue;
    row.className = `cell ${c.color}`;
    const val = row.querySelector(".val");
    val.textContent = c.text;
    if (c.detail) val.append(el("small", {}, c.detail));
    if (shown[key] !== undefined && shown[key] !== c.text && shown[key] !== "조회 안 됨" && c.text !== "조회 안 됨") {
      row.classList.add("flash");
      setTimeout(() => row.classList.remove("flash"), 3000);
    }
    shown[key] = c.text;
  }
  const run = state.active_run;
  $("runbar").replaceChildren(run
    ? el("span", {}, "회차: ", el("b", {}, `${run.strategy} ${run.n}회차 진행 중`), `  (시작 ${hms(run.started)} UTC)`)
    : el("span", {}, "진행 중인 회차 없음"));
}

function tick() {
  const now = new Date();
  $("utc").textContent = now.toISOString().slice(11, 19);
  $("kst").textContent = `(${new Date(now.getTime() + 9 * 3600e3).toISOString().slice(11, 19)} KST)`;
  $("stale").hidden = Date.now() - lastOk < 20000;
}

async function renderTimeline() {
  const events = await api("/api/events");
  $("events-empty").hidden = events.length > 0;
  $("events").replaceChildren(...events.map((e) => el("tr", {},
    el("td", {}, e.ts.replace("T", " ").replace("Z", "")), el("td", {}, e.label), el("td", {}, e.old), el("td", {}, e.new))));
}

function phaseButtons(run) {
  const label = (p) => state.phase_labels[p] || p;
  return el("div", { class: "phases" }, ...state.phases.map((p) => {
    const hit = run.phases[p];
    return el("button", { class: "act" + (hit ? " done" : ""), title: hit ? "다시 누르면 시각을 고친다" : "지금 시각으로 찍는다",
      onclick: async () => {
        let ts;
        if (hit) {
          ts = prompt(`${label(p)} 시각 (UTC). 비우면 지운다.`, hit.ts);
          if (ts === null) return;
        }
        await api(`/api/runs/${run.id}/phase`, "POST", hit ? { phase: p, ts } : { phase: p });
        await refresh(); renderRuns();
      } }, label(p), el("small", {}, hit ? `${hms(hit.ts)} ${hit.source}` : "-"));
  }));
}

function field(run, key, cls) {
  return el("input", { value: run[key] ?? "", class: cls || "", onchange: async (ev) => {
    const raw = ev.target.value.trim();
    const value = key === "note" ? raw : (raw === "" ? null : Number(raw));
    if (key !== "note" && raw !== "" && Number.isNaN(value)) return alert("숫자를 넣는다");
    await api(`/api/runs/${run.id}/update`, "POST", { [key]: value });
  } });
}

async function renderRuns() {
  const data = await api("/api/runs");
  const run = state.active_run;
  const box = $("run-active");
  if (run) {
    box.replaceChildren(el("h3", {}, `${run.strategy} ${run.n}회차 진행 중`), phaseButtons(run),
      el("button", { class: "act", onclick: async () => {
        if (!confirm("이 회차를 끝낼까요?")) return;
        await api(`/api/runs/${run.id}/end`, "POST", {}); await refresh(); renderRuns();
      } }, "회차 끝내기"));
  } else {
    const sel = el("select", {}, ...state.strategies.map((s) => el("option", {}, s)));
    const num = el("input", { type: "number", min: "1", value: "1", style: "width:5em" });
    box.replaceChildren(el("h3", {}, "새 회차"), sel, " ", num, " 회차 ",
      el("button", { class: "act", onclick: async () => {
        await api("/api/runs", "POST", { strategy: sel.value, n: Number(num.value) }); await refresh(); renderRuns();
      } }, "시작"));
  }
  const metrics = (state.snapshot && state.snapshot.drtest.metrics) || {};
  const names = Object.keys(metrics);
  $("drtest").textContent = names.length
    ? names.map((n) => `${n} = ${metrics[n].value}`).join("   ·   ")
    : "아직 올라온 지표가 없다" + (state.snapshot && state.snapshot.drtest.error ? ` (${state.snapshot.drtest.error})` : "") + ".";
  $("run-list").replaceChildren(...data.runs.map((r) => el("tr", {},
    el("td", {}, r.strategy), el("td", {}, String(r.n)), el("td", {}, r.started.replace("T", " ").replace("Z", "")),
    el("td", {}, fmtSec(r.computed.rto_total)), el("td", {}, fmtSec(r.computed.rto_tech)), el("td", {}, fmtSec(r.computed.failback)),
    el("td", {}, field(r, "rpo")), el("td", {}, field(r, "lost")), el("td", {}, field(r, "dup")), el("td", {}, field(r, "note", "note")),
    el("td", {}, el("button", { class: "act", onclick: async () => {
      if (!confirm(`${r.strategy} ${r.n}회차 기록을 지울까요?`)) return;
      await api(`/api/runs/${r.id}`, "DELETE"); await refresh(); renderRuns();
    } }, "지우기")))));
  $("summary").replaceChildren(...Object.entries(data.summary).map(([name, s]) => el("tr", {},
    el("td", {}, name), el("td", {}, String(s.count)), el("td", {}, fmtSec(s.rto_total)), el("td", {}, fmtSec(s.rto_tech)),
    el("td", {}, fmtSec(s.failback)), el("td", {}, s.rpo === null ? "-" : String(s.rpo)))));
}

let tab = "demo";
function showTab(name) {
  tab = name;
  document.querySelectorAll(".tab").forEach((m) => { m.hidden = m.id !== name; });
  document.querySelectorAll("nav button").forEach((b) => b.classList.toggle("on", b.dataset.tab === name));
  if (name === "timeline") renderTimeline();
  if (name === "runs" || name === "compare") renderRuns();
}

async function refresh() {
  try {
    state = await (await fetch("/api/state")).json();
    lastOk = Date.now();
    renderDemo();
    if (!$("links").childElementCount) {
      for (const [name, url] of Object.entries(state.links)) $("links").append(el("a", { href: url, target: "_blank", rel: "noopener" }, `${name} →`));
    }
    if (tab === "timeline") renderTimeline();
  } catch (e) { /* 프로그램이 꺼져 있으면 위쪽 경고가 뜬다 */ }
}

buildCells();
document.querySelectorAll("nav button").forEach((b) => { b.onclick = () => showTab(b.dataset.tab); });
refresh(); tick();
setInterval(refresh, 5000);
setInterval(tick, 1000);
