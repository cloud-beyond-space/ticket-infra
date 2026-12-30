import { useCallback, useEffect, useState } from "react";
import { api } from "./api.js";
import { PHASES, fmtSec, hms } from "./model.js";

const day = (iso) => iso.replace("T", " ").replace("Z", "");
const ask = async (fn) => { try { await fn(); } catch (e) { alert(e.message); } };

export function Timeline({ tick }) {
  const [events, setEvents] = useState(null);
  useEffect(() => { api("/api/events").then(setEvents).catch(() => {}); }, [tick]);
  if (!events) return <section className="page" />;
  return (
    <section className="page">
      <h2>시간표</h2>
      <p className="lead">칸의 값이 바뀔 때마다 한 줄씩 쌓인다. 시각은 UTC다.</p>
      {events.length === 0 ? <p className="empty">아직 바뀐 것이 없다.</p> : (
        <table className="list">
          <thead><tr><th>시각 (UTC)</th><th>무엇</th><th>이전</th><th>이후</th></tr></thead>
          <tbody>{events.map((e) => <tr key={e.id}><td>{day(e.ts)}</td><td>{e.label}</td><td>{e.old}</td><td>{e.new}</td></tr>)}</tbody>
        </table>
      )}
    </section>
  );
}

function PhaseButtons({ run, labels, reload }) {
  const press = (phase, mark) => ask(async () => {
    let body = { phase };
    if (mark) {
      const ts = prompt(`${labels[phase] || phase} 시각 (UTC). 비우면 지운다.`, mark.ts);
      if (ts === null) return;
      body = { phase, ts };
    }
    await api(`/api/runs/${run.id}/phase`, "POST", body);
    reload();
  });
  return (
    <div className="phases">
      {PHASES.map((p) => {
        const mark = run.phases[p];
        return (
          <button key={p} className={mark ? "done" : ""} title={mark ? "다시 누르면 시각을 고친다" : "지금 시각으로 찍는다"} onClick={() => press(p, mark)}>
            {labels[p] || p}<small>{mark ? `${hms(mark.ts)} ${mark.source}` : "-"}</small>
          </button>
        );
      })}
    </div>
  );
}

function Field({ run, name, wide }) {
  const save = (ev) => ask(async () => {
    const raw = ev.target.value.trim();
    const value = name === "note" ? raw : (raw === "" ? null : Number(raw));
    if (name !== "note" && raw !== "" && Number.isNaN(value)) throw new Error("숫자를 넣는다");
    await api(`/api/runs/${run.id}/update`, "POST", { [name]: value });
  });
  return <input className={wide ? "note" : ""} defaultValue={run[name] ?? ""} onBlur={save} />;
}

export function useRuns(tick) {
  const [data, setData] = useState(null);
  const [n, setN] = useState(0);
  useEffect(() => { api("/api/runs").then(setData).catch(() => {}); }, [tick, n]);
  return [data, useCallback(() => setN((v) => v + 1), [])];
}

export function Runs({ state, tick, refresh }) {
  const [data, reloadRuns] = useRuns(tick);
  const [strategy, setStrategy] = useState("웜");
  const [num, setNum] = useState(1);
  const reload = () => { refresh(); reloadRuns(); };
  const run = state.active_run;
  const metrics = (state.snapshot && state.snapshot.drtest.metrics) || {};
  const error = state.snapshot && state.snapshot.drtest.error;
  return (
    <section className="page">
      <h2>회차 기록</h2>
      {run ? (
        <div className="block">
          <h3>{run.strategy} {run.n}회차 진행 중</h3>
          <PhaseButtons run={run} labels={state.phase_labels} reload={reload} />
          <button onClick={() => confirm("이 회차를 끝낼까요?") && ask(async () => { await api(`/api/runs/${run.id}/end`, "POST", {}); reload(); })}>회차 끝내기</button>
        </div>
      ) : (
        <div className="block">
          <h3>새 회차</h3>
          <select value={strategy} onChange={(e) => setStrategy(e.target.value)}>{state.strategies.map((s) => <option key={s}>{s}</option>)}</select>{" "}
          <input type="number" min="1" value={num} onChange={(e) => setNum(e.target.value)} style={{ width: "5em" }} /> 회차{" "}
          <button onClick={() => ask(async () => { await api("/api/runs", "POST", { strategy, n: Number(num) }); reload(); })}>회차 시작</button>
        </div>
      )}
      <h3>DR/Test 지표</h3>
      <p className="lead">{Object.keys(metrics).length
        ? Object.entries(metrics).map(([name, m]) => `${name} = ${m.value}`).join(",  ")
        : `아직 올라온 지표가 없다${error ? ` (${error})` : ""}.`}</p>
      <h3>회차 목록 <a href="/api/runs.csv">CSV로 내려받기</a></h3>
      <table className="list">
        <thead><tr><th>구성</th><th>회차</th><th>시작 (UTC)</th><th>전체 RTO</th><th>기술 RTO</th><th>페일백</th><th>RPO(초)</th><th>사라진 예매</th><th>이중 예매</th><th>메모</th><th /></tr></thead>
        <tbody>{data && data.runs.map((r) => (
          <tr key={r.id}>
            <td>{r.strategy}</td><td>{r.n}</td><td>{day(r.started)}</td>
            <td>{fmtSec(r.computed.rto_total)}</td><td>{fmtSec(r.computed.rto_tech)}</td><td>{fmtSec(r.computed.failback)}</td>
            <td><Field run={r} name="rpo" /></td><td><Field run={r} name="lost" /></td><td><Field run={r} name="dup" /></td><td><Field run={r} name="note" wide /></td>
            <td><button onClick={() => confirm(`${r.strategy} ${r.n}회차 기록을 지울까요?`) && ask(async () => { await api(`/api/runs/${r.id}`, "DELETE"); reload(); })}>지우기</button></td>
          </tr>
        ))}</tbody>
      </table>
    </section>
  );
}

export function Compare({ tick }) {
  const [data] = useRuns(tick);
  return (
    <section className="page">
      <h2>구성 비교</h2>
      <p className="lead">끝난 회차의 구성별 중앙값이다. 약식 회차는 넣지 않는다.</p>
      <table className="list">
        <thead><tr><th>구성</th><th>끝난 회차</th><th>전체 RTO</th><th>기술 RTO</th><th>페일백</th><th>RPO(초)</th></tr></thead>
        <tbody>{data && Object.entries(data.summary).map(([name, s]) => (
          <tr key={name}><td>{name}</td><td>{s.count}</td><td>{fmtSec(s.rto_total)}</td><td>{fmtSec(s.rto_tech)}</td><td>{fmtSec(s.failback)}</td><td>{s.rpo === null ? "-" : s.rpo}</td></tr>
        ))}</tbody>
      </table>
    </section>
  );
}
