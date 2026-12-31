/* 시연 화면 안에 들어가는 DR 판단, 사람 승인. 구성도 가운데 상자(요약)와 옆 패널 칸(자세한 값, 입력, 승인)이 있다. */
import { useEffect, useRef, useState } from "react";
import { api } from "./api.js";
import { hms } from "./model.js";

const STATUS_COLOR = { OK: "green", WARN: "yellow", FAIL: "red", INFO: "gray", SKIP: "gray", PENDING: "yellow" };
const JUDGE = [["1", "사용자 영향"], ["2", "최근 변경"], ["3", "리전 범위"], ["4", "AWS 안에서 복구"], ["5", "Azure 준비"], ["6", "선언 마감"]];
const mmss = (s) => `${s < 0 ? "-" : ""}${Math.floor(Math.abs(s) / 60)}:${String(Math.floor(Math.abs(s)) % 60).padStart(2, "0")}`;

const SHORT = { none: "결과 없음", false_alarm: "오탐 확인 후 종료", rollback: "롤백 먼저 (DR 아님)", fix_in_aws: "AWS 안에서 복구",
  hold: "선언 보류 (Azure 확인)", declare: "DR 선언 판단 (사람)", wait: "선언 마감까지 대기" };

/* 구성도 가운데 위 상자. 평소에는 사전 점검(0번) 요약, 장애가 의심되면 판단 1~6번의 결론. */
export function DrBox({ snap, at }) {
  if (!snap) return null;
  const { drcheck, suspect } = snap;
  let color = "gray", body;
  if (!drcheck.configured) {
    body = <div className="row"><span>판단 스크립트 미설정</span></div>;
  } else if (drcheck.judge_on) {
    const pos = drcheck.position;
    color = pos.color;
    body = (
      <>
        <div className={`vd ${pos.color}`}><i className="dot" />{SHORT[pos.key]}</div>
        {JUDGE.map(([num, name]) => {
          const end = drcheck.judge.groups[num] && drcheck.judge.groups[num].conclusion;
          return (
            <div key={num} className={`row ${pos.at === num ? "now" : ""}`} title={end ? end.detail : ""}>
              <span>{num}. {name}</span><i className={`dot ${end ? STATUS_COLOR[end.status] : "gray"}`} />
            </div>
          );
        })}
      </>
    );
  } else {
    const group = drcheck.precheck.groups["0"];
    const items = group ? group.items : [];
    const count = (st) => items.filter((i) => i.status === st).length;
    const bad = items.filter((i) => i.status === "FAIL" || i.status === "WARN");
    color = !group ? "gray" : count("FAIL") ? "red" : count("WARN") ? "yellow" : "green";
    body = !group ? <div className="row"><span>{drcheck.precheck.error ? "사전 점검 조회 안 됨" : "사전 점검 기다리는 중"}</span></div> : (
      <>
        <div className={`vd ${color}`}><i className="dot" />{count("FAIL") ? "전환 준비 안 됨" : "전환 준비됨"}</div>
        <div className="row"><span>사전 점검(0번)</span></div>
        <div className="row"><b>정상 {count("OK")} · 주의 {count("WARN")} · 실패 {count("FAIL")}</b></div>
        {bad.slice(0, 4).map((i) => (
          <div key={i.name} className="row" title={i.detail}><span>{i.name}</span><i className={`dot ${STATUS_COLOR[i.status]}`} /></div>
        ))}
        {bad.length === 0 && <div className="row dimrow"><span>1~6번은 장애가 의심될 때 돈다</span></div>}
      </>
    );
  }
  return (
    <div className={`gap card drbox ${color}`} style={at}>
      <div className="bt"><b>DR 판단</b><span className={suspect.on ? "sus" : ""}>{suspect.on ? "장애 의심" : "평소"}</span></div>
      {body}
    </div>
  );
}

/* 구성도 가운데 상자. 승인을 기다리는 중이면 기다린 시간과 목표 시간, 아니면 큰 승인 4곳의 목표 시간. */
export function ApprovalBox({ snap, at }) {
  const now = useNow();
  if (!snap) return null;
  const { pending, targets, steps } = snap.approval;
  if (pending) {
    const waited = (now - Date.parse(pending.asked_at)) / 1000;
    const target = pending.target_min;
    const over = target !== null && target !== undefined && waited > target * 60;
    return (
      <div className={`gap card drbox apbox wait ${over ? "red" : "yellow"}`} style={at}>
        <div className="bt"><b>승인 대기</b><span className="sus">{pending.irreversible ? "되돌릴 수 없음" : "사람 승인"}</span></div>
        <div className="vd">{pending.name}</div>
        <div className="big">{mmss(waited)}</div>
        <div className="row"><span>목표</span><b>{target === null || target === undefined ? "없음" : `${target}분${over ? " (넘김)" : ""}`}</b></div>
        <div className="row dimrow"><span>오른쪽 칸에서 승인한다</span></div>
      </div>
    );
  }
  return (
    <div className="gap card drbox apbox" style={at}>
      <div className="bt"><b>사람 승인</b><span>목표 시간</span></div>
      {steps.filter((s) => s.major).map((s) => (
        <div key={s.step} className="row"><span>{s.name}</span><b>{targets[s.step] === undefined ? "-" : `${targets[s.step]}분`}</b></div>
      ))}
      <div className="row dimrow"><span>기다리는 승인 없음</span></div>
    </div>
  );
}

function useNow() {
  const [now, setNow] = useState(Date.now());
  useEffect(() => { const t = setInterval(() => setNow(Date.now()), 1000); return () => clearInterval(t); }, []);
  return now;
}

/* 기다리는 승인. 시간이 지나도 스스로 진행하지 않는다. 승인만 있고 중단은 터미널에서 한다. */
export function Pending({ p, readOnly, refresh, user, canDecline }) {
  const now = useNow();
  const [who, setWho] = useState(() => { try { return localStorage.getItem("drwatch-who") || ""; } catch (e) { return ""; } });
  const [armed, setArmed] = useState(false);
  const [error, setError] = useState("");
  const waited = (now - Date.parse(p.asked_at)) / 1000;
  const left = p.target_min === null || p.target_min === undefined ? null : p.target_min * 60 - waited;
  const approve = async () => {
    if (p.irreversible && !armed) { setArmed(true); return; }
    try {
      try { localStorage.setItem("drwatch-who", who); } catch (e) { /* 저장이 막혀 있어도 승인은 된다 */ }
      await api(`/api/approval/${p.id}/approve`, "POST", { who });
      setError(""); refresh();
    } catch (e) { setError(e.message); setArmed(false); }
  };
  const decline = async () => {
    try { await api("/api/run/decline", "POST", {}); setError(""); refresh(); } catch (e) { setError(e.message); }
  };
  return (
    <div className={`card pending ${left !== null && left < 0 ? "over" : ""}`} role="alert">
      <h3><span>승인 대기: {p.name}</span><span>{p.script} {p.strategy && `[${p.strategy}]`}</span></h3>
      {p.irreversible && <span className="irr">되돌릴 수 없음</span>}
      <p className="q">{p.label}</p>
      <div className="timer">
        <div><span>기다린 시간</span><b>{mmss(waited)}</b></div>
        {left === null ? <div><span>목표 시간</span><b className="none">없음</b></div>
          : <div><span>{left >= 0 ? `남은 시간 (목표 ${p.target_min}분)` : `목표 ${p.target_min}분을 넘김`}</span><b>{mmss(Math.abs(left))}</b></div>}
      </div>
      {readOnly ? <p className="dim">예시 화면에서는 승인할 수 없다.</p> : (
        <div className="act">
          {user ? <span>승인자 <b>{user}</b></span>
            : <input value={who} onChange={(e) => setWho(e.target.value)} placeholder="승인자 이름" aria-label="승인자 이름" maxLength={40} />}
          <button className="go" onClick={approve} disabled={!user && !who.trim()}>
            {p.irreversible && armed ? "한 번 더 누르면 승인" : "승인"}
          </button>
          {armed && <button onClick={() => setArmed(false)}>취소</button>}
          {canDecline && <button onClick={decline} title="터미널에서 yes가 아닌 답을 친 것과 같다. 스크립트가 이 질문에서 끝난다">승인하지 않고 멈춤</button>}
        </div>
      )}
      <p className="dim">{canDecline ? "화면에서 시작한 실행이다. 승인하지 않으면 스크립트는 이 질문에서 끝난다." : "터미널에서 yes를 쳐도 된다. 중단은 터미널에서 한다."}</p>
      {error && <p className="fail">{error}</p>}
    </div>
  );
}

function Rows({ items }) {
  return (
    <ul className="jrows">
      {items.map((i) => (
        <li key={i.name} className={STATUS_COLOR[i.status] || "gray"} title={i.detail}>
          <i className="dot" /><span className="nm">{i.name}</span><span className="dt">{i.detail}</span>
        </li>
      ))}
    </ul>
  );
}

/* 평소에는 사전 점검(0번), 장애가 의심되면 판단 1~6번. 값은 DR팀 스크립트(dr/check)를 그대로 돌린 결과다. */
export function JudgeCard({ snap, readOnly, refresh }) {
  const [all, setAll] = useState(true);   // 기본은 전부 보기. 누르면 문제 있는 항목만 남긴다
  const { drcheck, suspect } = snap;
  const toggle = async () => { await api("/api/judge", "POST", { on: !drcheck.manual }); refresh(); };
  const head = <h3><span>DR 판단</span><span>{suspect.on ? `장애 의심: ${suspect.reason}` : "평소 상태"}</span></h3>;
  if (!drcheck.configured) {
    return <div className="card judgecard">{head}<p className="dim">판단 스크립트 위치(dr_scripts.repo_dir)가 설정되지 않았다.</p></div>;
  }
  const button = !readOnly && <button className="mini link" onClick={toggle}>{drcheck.manual ? "판단 반복 멈춤" : "판단 1~6번 지금 돌리기"}</button>;
  if (drcheck.judge_on) {
    const pos = drcheck.position, j = drcheck.judge;
    return (
      <div className={`card judgecard ${pos.color}`}>
        {head}
        <p className={`verdict ${pos.color}`}><i className="dot" />{pos.text}</p>
        <ul className="jrows">
          {JUDGE.map(([num, name]) => {
            const end = j.groups[num] && j.groups[num].conclusion;
            const detail = (j.groups[num] ? j.groups[num].items : []).map((i) => `${i.name}: ${i.detail}`).join("\n");
            return (
              <li key={num} className={`${end ? STATUS_COLOR[end.status] : "gray"} ${pos.at === num ? "now" : ""}`} title={detail}>
                <i className="dot" /><span className="nm">{num}. {name}</span><span className="dt">{end ? end.detail : "결과 없음"}</span>
              </li>
            );
          })}
        </ul>
        <p className="dim">{j.at ? `${hms(j.at)} UTC 판단, 1분마다 다시` : j.error || "첫 결과를 기다리는 중"} {button}</p>
      </div>
    );
  }
  const pre = drcheck.precheck, group = pre.groups["0"];
  const end = group && group.conclusion;
  // 제목은 개수로 말한다. 스크립트의 끝 안내문("FAIL 항목을 고친 뒤 다시 점검")은 터미널에서 돌린 사람에게 하는 말이라 쓰지 않는다
  const n = group ? group.items.length : 0;
  const fails = group ? group.items.filter((i) => i.status === "FAIL").length : 0;
  const warns = group ? group.items.filter((i) => i.status === "WARN").length : 0;
  const color = !group ? "gray" : fails ? "red" : warns ? "yellow" : "green";
  const title = fails ? `${n}개 중 ${fails}개 실패${warns ? `, 주의 ${warns}개` : ""}` : warns ? `${n}개 중 주의 ${warns}개` : `${n}개 모두 정상`;
  return (
    <div className={`card judgecard ${color}`}>
      {head}
      {!group ? <p className="dim">{pre.error ? `사전 점검 조회 안 됨: ${pre.error}` : "첫 사전 점검을 기다리는 중"}</p> : (
        <>
          <p className={`verdict ${color}`}><i className="dot" />사전 점검(0번): {title}</p>
          <Rows items={all ? group.items : group.items.filter((i) => i.status === "FAIL" || i.status === "WARN")} />
          {group.items.some((i) => i.status !== "FAIL" && i.status !== "WARN") && (
            <button className="mini link left" onClick={() => setAll(!all)}>
              {all ? "문제 있는 항목만 보기" : `정상 항목 ${group.items.filter((i) => i.status !== "FAIL" && i.status !== "WARN").length}개도 보기`}
            </button>
          )}
        </>
      )}
      <p className="dim">{pre.at ? `${hms(pre.at)} UTC 점검. ` : ""}1~6번은 경보나 연속 실패 때 자동으로 돈다. {button}</p>
    </div>
  );
}

/* 사람 승인 지점마다 넣는 목표 시간(분). 남은 시간 표시에만 쓰이고, 지나도 스크립트는 스스로 진행하지 않는다. */
export function TargetsCard({ approval, readOnly, refresh }) {
  const [edit, setEdit] = useState(null);
  const [all, setAll] = useState(false);
  const [opened, setOpened] = useState(false);
  const [saved, setSaved] = useState("");
  useEffect(() => { if (edit === null) setEdit({ ...approval.targets }); }, [approval.targets, edit]);
  if (edit === null) return null;
  if (!opened && !approval.pending) {
    const set = approval.steps.filter((s) => s.major && approval.targets[s.step] !== undefined).length;
    return (
      <div className="card targets folded">
        <h3><span>사람 승인 목표 시간</span><span>큰 승인 4곳 중 {set}곳 설정 <button className="mini link" onClick={() => setOpened(true)}>펼치기</button></span></h3>
      </div>
    );
  }
  const steps = approval.steps.filter((s) => all || s.major);
  const save = async () => {
    try { await api("/api/settings", "POST", { approval_targets: edit }); setSaved("저장했다"); refresh(); } catch (e) { setSaved(e.message); }
  };
  return (
    <div className="card targets">
      <h3><span>사람 승인 목표 시간</span><span>분 {!approval.pending && <button className="mini link" onClick={() => setOpened(false)}>접기</button>}</span></h3>
      <table><tbody>
        {steps.map((s) => (
          <tr key={s.step} className={approval.pending && approval.pending.step === s.step ? "now" : ""}>
            <td className="t">{s.name}</td>
            <td className="num">
              <input type="number" min="0" max="600" step="0.5" aria-label={`${s.name} 목표 분`} disabled={readOnly}
                value={edit[s.step] ?? ""} onChange={(e) => { setSaved(""); setEdit({ ...edit, [s.step]: e.target.value }); }} />
            </td>
          </tr>
        ))}
      </tbody></table>
      <p className="dim">
        {!readOnly && <button className="mini" onClick={save}>저장</button>} {saved}
        <button className="mini link" onClick={() => setAll(!all)}>{all ? "큰 승인 4곳만" : "승인 단계 전부 보기"}</button>
      </p>
    </div>
  );
}

const KIND = { failover: "전환 (AWS → Azure)", failback: "복귀 (Azure → AWS)", inject: "장애 주입", release: "장애 주입 해제" };

/* 전환·복귀 스크립트를 화면에서 시작한다. DR팀 스크립트를 그대로 실행하고 출력을 보여 준다.
   로그인한 계정만 누를 수 있고, 판단 결과가 맞지 않으면 잠겨 있다. 사유를 적으면 잠금을 풀 수 있다(훈련). */
export function RunCard({ run, suspect, readOnly, refresh, user }) {
  const [opened, setOpened] = useState(false);  // 평소에는 접혀 있다
  const [armed, setArmed] = useState(null);     // 한 번 더 눌러야 시작한다
  const [unlock, setUnlock] = useState(null);   // 잠금을 풀 종류
  const [reason, setReason] = useState("");
  const [step, setStep] = useState("");
  const [error, setError] = useState("");
  const box = useRef(null);
  const count = run ? run.lines.length : 0;
  useEffect(() => { if (box.current) box.current.scrollTop = box.current.scrollHeight; }, [count]);
  const needed = !!(suspect && suspect.on) || !!(run && run.running);   // 쓸 일이 생겼을 때
  const Fold = () => (needed ? null : <button className="mini link" onClick={() => setOpened(!opened)}>{opened ? "접기" : "펼치기"}</button>);
  if (!needed && !opened) {
    const last = run && run.job && run.job.ended_at;
    return (
      <div className="card runcard folded">
        <h3><span>DR 실행</span><span>{last ? `마지막 실행 ${hms(run.job.ended_at)} UTC, 종료 코드 ${run.job.exit_code}` : "평소에는 접어 둔다"} <Fold /></span></h3>
      </div>
    );
  }
  if (readOnly) {
    return (
      <div className="card runcard">
        <h3><span>DR 실행</span><span>예시 화면 <Fold /></span></h3>
        <div className="act"><button disabled>전환 시작</button><button disabled>복귀 시작</button></div>
        <p className="dim">예시 화면에서는 실행할 수 없다. 실제 화면에서는 로그인한 계정만 누를 수 있고, 판단 결과가 "DR 선언 판단"일 때 전환 시작이 열린다.</p>
      </div>
    );
  }
  if (!run) return null;
  const start = async (kind, force) => {
    if (armed !== kind) { setArmed(kind); setError(""); return; }
    try {
      await api("/api/run", "POST", { kind, force, reason, from_step: step });
      setArmed(null); setUnlock(null); setReason(""); setStep(""); setError(""); refresh();
    } catch (e) { setError(e.message); setArmed(null); }
  };
  const job = run.job;
  return (
    <div className={`card runcard ${run.running ? "on" : ""}`}>
      <h3><span>DR 실행</span><span>{run.running ? `${KIND[job.kind]} 실행 중` : user ? `${user} 로그인` : "로그인 필요"} <Fold /></span></h3>
      {!run.running && (
        <>
          {["failover", "failback"].map((kind) => {
            const g = run.gates[kind];
            const forcing = unlock === kind;
            return (
              <div key={kind} className="gate">
                <div className="act">
                  <button className={g.ok || forcing ? "go" : ""} disabled={!(g.ok || (forcing && reason.trim().length >= 5))}
                    onClick={() => start(kind, !g.ok)}>
                    {armed === kind ? "한 번 더 누르면 시작" : `${KIND[kind]} 시작`}
                  </button>
                  {armed === kind && <button onClick={() => setArmed(null)}>취소</button>}
                  {!g.ok && g.forceable && !forcing && <button className="mini link" onClick={() => { setUnlock(kind); setArmed(null); }}>잠금 풀기</button>}
                </div>
                <p className={`dim ${g.ok ? "" : "locked"}`}>{g.ok ? "열림: " : "잠김: "}{g.why}</p>
                {forcing && (
                  <div className="act">
                    <input value={reason} onChange={(e) => setReason(e.target.value)} placeholder="잠금을 푸는 사유 (예: 5회차 훈련)" aria-label="잠금을 푸는 사유" maxLength={200} />
                    <button onClick={() => { setUnlock(null); setReason(""); setArmed(null); }}>닫기</button>
                  </div>
                )}
              </div>
            );
          })}
          <p className="dim">이어서 할 단계 <input className="stepin" type="number" min="0" max="10" value={step} onChange={(e) => setStep(e.target.value)} aria-label="이어서 할 단계" /> (비우면 처음부터. 스크립트의 FROM_STEP)</p>
        </>
      )}
      {error && <p className="fail">{error}</p>}
      {job && (
        <>
          <p className="dim">{job.started_by}, {hms(job.started_at)} UTC 시작{job.forced ? `, 잠금 풀고 실행(${job.reason})` : ""}
            {job.ended_at ? `, ${hms(job.ended_at)} 끝 (종료 코드 ${job.exit_code})` : ""}</p>
          <pre className="runlog" ref={box} aria-label="스크립트 출력">{run.lines.map((l) => `${hms(l.ts)}  ${l.text}`).join("\n")}</pre>
        </>
      )}
      <p className="dim">DR팀 스크립트(failover.sh, failback.sh)를 그대로 실행한다. 같은 스크립트를 터미널에서 실행해도 된다.</p>
    </div>
  );
}

/* 장애 주입(훈련용). 장애를 만드는 버튼이라 훈련 회차가 진행 중일 때만 보이고, 로그인한 계정이 "주입"이라고 직접 쳐야 열린다.
   DR팀 스크립트(dr/inject.sh)를 그대로 실행한다. 주입 권한 자체는 DR팀이 훈련 때만 켠다. */
export function InjectCard({ inject, run, active, readOnly, refresh, user }) {
  const [word, setWord] = useState("");
  const [error, setError] = useState("");
  const count = inject ? inject.count : null;
  const injected = count !== null && count > 0;
  const busy = !!(run && run.running && run.job && (run.job.kind === "inject" || run.job.kind === "release"));
  if (!active && !injected && !busy) {   // 평소에는 한 줄만. 버튼은 회차를 시작해야 나온다
    return (
      <div className="card injectcard folded">
        <h3><span>장애 주입 (훈련)</span><span>회차를 시작하면 열린다 {!readOnly && <a className="mini link" href="#runs">회차 시작하러 가기</a>}</span></h3>
      </div>
    );
  }
  const gates = (run && run.gates) || {};
  const start = async (kind) => {
    try {
      await api("/api/run", "POST", { kind, confirm: word });
      setWord(""); setError(""); refresh();
    } catch (e) { setError(e.message); }
  };
  const gi = gates.inject || { ok: false, why: "" }, gr = gates.release || { ok: false, why: "" };
  return (
    <div className={`card injectcard ${injected ? "on" : ""}`}>
      <h3><span>장애 주입 (훈련)</span><span>{count === null ? (inject && inject.configured ? "상태 조회 안 됨" : "NACL 미설정") : `주입 규칙 ${count}/${inject.total}`}</span></h3>
      {readOnly ? <p className="dim">예시 화면에서는 실행할 수 없다.</p> : (
        <>
          {!injected && (
            <div className="gate">
              <div className="act">
                <input value={word} onChange={(e) => setWord(e.target.value)} placeholder='"주입"이라고 입력' aria-label="주입이라고 입력" maxLength={10} disabled={!gi.ok} />
                <button className="go" disabled={!gi.ok || word.trim() !== "주입" || busy} onClick={() => start("inject")}>장애 주입</button>
              </div>
              <p className={`dim ${gi.ok ? "" : "locked"}`}>{gi.ok ? "열림: " : "잠김: "}{gi.why}</p>
              <p className="dim">누르면 인터넷 → ALB(80, 443)와 앱 → RDS(3306)가 바로 막힌다. 이 시각이 T0로 찍힌다.</p>
            </div>
          )}
          {(injected || count === null) && (
            <div className="gate">
              <div className="act"><button disabled={!gr.ok || busy} onClick={() => start("release")}>주입 해제</button></div>
              <p className="dim">{gr.ok ? "넣은 규칙만 지운다." : `잠김: ${gr.why}`}</p>
            </div>
          )}
        </>
      )}
      {error && <p className="fail">{error}</p>}
      {busy && <pre className="runlog">{run.lines.map((l) => `${hms(l.ts)}  ${l.text}`).join("\n")}</pre>}
      {user ? null : <p className="dim">로그인한 계정만 실행할 수 있다.</p>}
    </div>
  );
}
