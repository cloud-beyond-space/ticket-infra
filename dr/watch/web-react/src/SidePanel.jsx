import { useState } from "react";
import { InjectCard, JudgeCard, Pending, RunCard, TargetsCard } from "./Panels.jsx";
import { fmtSec } from "./model.js";

/* 오른쪽 칸의 칸들. 순서를 바꾸고 숨길 수 있다. 배치는 이 브라우저에 저장된다.
   승인 대기 상자는 여기 들어 있지 않다: 항상 맨 위에 뜨고 숨길 수 없다. */
const CARDS = [["svc", "서비스 헬스"], ["inject", "장애 주입 (훈련)"], ["run", "DR 실행"], ["judge", "DR 판단"], ["targets", "사람 승인 목표 시간"],
  ["phases", "시간표"], ["rto", "RTO"], ["events", "최근 변화"], ["more", "기록"]];
const IDS = CARDS.map(([id]) => id);
const KEY = "drwatch-side-layout";

/* 저장된 배치를 읽는다. 모르는 칸은 버리고, 새로 생긴 칸은 뒤에 붙인다. */
export function cleanLayout(saved) {
  const order = ((saved && saved.order) || []).filter((id, i, arr) => IDS.includes(id) && arr.indexOf(id) === i);
  return { order: [...order, ...IDS.filter((id) => !order.includes(id))],
    hidden: ((saved && saved.hidden) || []).filter((id) => IDS.includes(id)) };
}

export function moveBefore(order, id, target) {
  if (id === target) return order;
  const rest = order.filter((x) => x !== id);
  const at = target === null ? rest.length : rest.indexOf(target);
  return [...rest.slice(0, at), id, ...rest.slice(at)];
}

function useLayout() {
  const [layout, setLayout] = useState(() => {
    try { return cleanLayout(JSON.parse(localStorage.getItem(KEY))); } catch (e) { return cleanLayout(null); }
  });
  const save = (next) => {
    setLayout(next);
    try { localStorage.setItem(KEY, JSON.stringify(next)); } catch (e) { /* 저장이 막혀 있어도 이번 화면에서는 바뀐다 */ }
  };
  return [layout, save];
}

export default function SidePanel({ vm, run, readOnly, refresh, user }) {
  const [layout, save] = useLayout();
  const [editing, setEditing] = useState(false);
  const [dragging, setDragging] = useState(null);
  const s = vm.service, snap = vm.snap;
  const Rto = ({ value }) => <b className={value === null ? "none" : ""}>{fmtSec(value)}</b>;

  const body = {
    svc: () => (
      <div className={`card ${s.color}`} id="svc">
        <h3><span>서비스 헬스</span><span>{vm.host}</span></h3>
        <div className={`big ${s.color}`}><span>{s.text}</span><span className="resp">응답: <b>{s.responder}</b></span></div>
        <div className="meta">{s.meta}</div>
      </div>
    ),
    inject: () => (snap && snap.inject
      ? <InjectCard inject={snap.inject} run={run} active={vm.active} readOnly={readOnly} refresh={refresh} user={user} /> : null),
    run: () => (snap ? <RunCard run={run} suspect={snap.suspect} readOnly={readOnly} refresh={refresh} user={user} /> : null),
    judge: () => (snap ? <JudgeCard snap={snap} readOnly={readOnly} refresh={refresh} /> : null),
    targets: () => (snap ? <TargetsCard approval={snap.approval} readOnly={readOnly} refresh={refresh} /> : null),
    phases: () => (
      <div className="card">
        <h3><span>시간표 ({vm.runTitle})</span><span>{vm.drphase}</span></h3>
        <table><tbody>
          {vm.phases.map((p) => (
            <tr key={p.key} className={[p.hit ? "" : "wait", p.now ? "now" : "", p.key === "FB_START" ? "sep" : ""].join(" ")}>
              <td className="t">{p.label}</td><td className="num">{p.time}</td><td className="src">{p.source}</td><td className="el">{p.elapsed}</td>
            </tr>
          ))}
        </tbody></table>
      </div>
    ),
    rto: () => (
      <div className="card">
        <h3><span>RTO</span><span>T6이 찍히면 계산</span></h3>
        <div className="rto">
          <div><span>전체 RTO (T6 − T0)</span><Rto value={vm.rto.total} /></div>
          <div><span>기술 RTO (T6 − T2)</span><Rto value={vm.rto.tech} /></div>
          <div className="fb"><span>페일백 (끝 − 시작)</span><Rto value={vm.rto.fb} /></div>
        </div>
      </div>
    ),
    events: () => (
      <div className="card">
        <h3><span>최근 변화</span><span>UTC</span></h3>
        <div id="events">
          {vm.events.length
            ? vm.events.map((e) => <div key={e.id}>{e.time}  <b>{e.label}</b>  {e.old} → <b>{e.next}</b></div>)
            : <div>아직 바뀐 것이 없다.</div>}
        </div>
      </div>
    ),
    more: () => (readOnly ? null : (
      <div className="card more">
        <h3><span>기록</span><span /></h3>
        <a href="#timeline">시간표 전체</a> <a href="#runs">회차 기록</a> <a href="#compare">구성 비교</a> <a href="#analysis">분석</a>
      </div>
    )),
  };

  // DR 실행 칸은 숨겨 놨더라도 쓸 일이 생기면(장애 의심, 실행 중) 다시 나타난다
  // 장애 주입 칸도 주입된 채로 남아 있으면 숨겨 놨더라도 나타난다(해제를 잊지 않게)
  const forced = (id) => (id === "run" && snap && (snap.suspect.on || (run && run.running)))
    || (id === "inject" && snap && snap.inject && snap.inject.count > 0);
  const shown = layout.order.filter((id) => !layout.hidden.includes(id) || forced(id));
  const hidden = layout.order.filter((id) => layout.hidden.includes(id) && !forced(id));
  const name = (id) => CARDS.find(([x]) => x === id)[1];
  const step = (id, by) => {
    const i = shown.indexOf(id), j = i + by;
    if (j < 0 || j >= shown.length) return;
    const swapped = [...shown];
    [swapped[i], swapped[j]] = [swapped[j], swapped[i]];
    save({ ...layout, order: [...swapped, ...layout.order.filter((x) => !swapped.includes(x))] });
  };

  return (
    <aside className={editing ? "editing" : ""}>
      {snap && snap.approval.pending && (
        <Pending p={snap.approval.pending} readOnly={readOnly} refresh={refresh} user={user} canDecline={!!(run && run.running)} />
      )}
      <div className="sidebar-tools">
        {snap && snap.pace && snap.pace.reason !== "늘 빠른 주기(설정)" && (
          <span className={`pace ${snap.pace.fast ? "fast" : ""}`}
            title="평소에는 15~60초마다, 장애가 의심되거나 훈련 중이면 5~15초마다 조회한다. 이유가 사라지고 5분 뒤 평소 주기로 돌아간다">
            {snap.pace.fast ? `빠른 주기: ${snap.pace.reason}${snap.pace.holding ? " (끝남, 5분 유지)" : ""}` : "평소 주기"}
          </span>
        )}
        <button className="mini link" onClick={() => setEditing(!editing)} aria-pressed={editing}>{editing ? "편집 끝" : "칸 편집"}</button>
        {editing && <button className="mini link" onClick={() => save(cleanLayout(null))}>처음 상태로</button>}
        {editing && <span className="dim">끌어서 순서를 바꾼다</span>}
      </div>
      {shown.map((id) => {
        const node = body[id]();
        if (!node) return null;
        return (
          <div key={id} className={`sideitem ${dragging === id ? "drag" : ""}`} draggable={editing}
            onDragStart={(e) => { setDragging(id); e.dataTransfer.effectAllowed = "move"; }}
            onDragOver={(e) => { if (dragging && dragging !== id) { e.preventDefault(); save({ ...layout, order: moveBefore(layout.order, dragging, id) }); } }}
            onDragEnd={() => setDragging(null)}>
            {editing && (
              <div className="itembar">
                <span className="grip" aria-hidden="true">⋮⋮</span><b>{name(id)}</b>
                <button className="mini" onClick={() => step(id, -1)} aria-label={`${name(id)} 위로`}>위로</button>
                <button className="mini" onClick={() => step(id, 1)} aria-label={`${name(id)} 아래로`}>아래로</button>
                <button className="mini" onClick={() => save({ ...layout, hidden: [...layout.hidden, id] })}>숨기기</button>
              </div>
            )}
            {node}
          </div>
        );
      })}
      {(editing || hidden.length > 0) && hidden.length > 0 && (
        <div className="sideitem hiddenlist">
          <div className="card">
            <h3><span>숨긴 칸</span><span>{hidden.length}개</span></h3>
            {hidden.map((id) => (
              <button key={id} className="mini" onClick={() => save({ ...layout, hidden: layout.hidden.filter((x) => x !== id) })}>{name(id)} 다시 붙이기</button>
            ))}
          </div>
        </div>
      )}
    </aside>
  );
}
