import { useEffect, useState } from "react";
import { useRuns } from "./Tables.jsx";
import { api } from "./api.js";
import { fmtSec } from "./model.js";

const day = (iso) => iso.replace("T", " ").replace("Z", "");

/* 끝난 회차 하나를 골라 Claude API로 분석 글을 받는다. 글은 서버가 회차마다 하나씩 저장한다. */
export default function Analysis({ tick }) {
  const [data] = useRuns(tick);
  const [picked, setPicked] = useState(null);
  const [info, setInfo] = useState(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const done = data ? data.runs.filter((r) => r.ended) : [];
  const run = done.find((r) => r.id === picked) || done[done.length - 1];
  const runId = run ? run.id : null;

  useEffect(() => {
    setInfo(null); setError("");
    if (runId !== null) api(`/api/runs/${runId}/analysis`).then(setInfo).catch((e) => setError(e.message));
  }, [runId]);

  const analyze = async () => {
    setBusy(true); setError("");
    try {
      const r = await api(`/api/runs/${runId}/analyze`, "POST", {});
      setInfo((old) => ({ ...old, analysis: r.analysis }));
    } catch (e) { setError(e.message); }
    setBusy(false);
  };

  if (!data) return <section className="page" />;
  const saved = info && info.analysis;
  return (
    <section className="page">
      <h2>분석</h2>
      <p className="lead">끝난 회차의 단계 시각과 그 사이 시간표를 Claude API에 보내 정리한 글을 받는다. 누를 때만 보낸다.</p>
      {!run ? <p className="empty">끝난 회차가 없다. 회차 기록 탭에서 회차를 끝내면 여기서 고를 수 있다.</p> : (
        <>
          <div className="block">
            <select value={run.id} onChange={(e) => setPicked(Number(e.target.value))} disabled={busy}>
              {done.map((r) => <option key={r.id} value={r.id}>{r.strategy} {r.n}회차 ({day(r.started)})</option>)}
            </select>{" "}
            <button onClick={analyze} disabled={busy || !info}>{busy ? "분석하는 중" : saved ? "다시 분석" : "분석하기"}</button>
            <span className="facts">전체 RTO {fmtSec(run.computed.rto_total)}, 기술 RTO {fmtSec(run.computed.rto_tech)}, 페일백 {fmtSec(run.computed.failback)}</span>
            {info && <p className="sent">{info.mask
              ? "자원 이름, 서비스 주소, IP는 가려서 보낸다."
              : "자원 이름과 주소를 가리지 않고 보낸다 (config.json의 ai.mask가 꺼져 있다)."} 모델은 {info.model}.</p>}
          </div>
          {busy && <p className="lead">답이 오는 데 수십 초 걸릴 수 있다.</p>}
          {error && <p className="fail">{error}</p>}
          {saved ? (
            <article className="analysis">
              <p className="when">{day(saved.ts)} UTC에 받은 글, {saved.model}{saved.masked ? ", 이름 가림" : ""}</p>
              <div className="text">{saved.text}</div>
            </article>
          ) : info && !busy && !error && <p className="empty">이 회차는 아직 분석하지 않았다.</p>}
        </>
      )}
    </section>
  );
}
