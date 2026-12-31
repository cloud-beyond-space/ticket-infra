import { useCallback, useEffect, useRef, useState } from "react";
import Diagram, { Legend } from "./Diagram.jsx";
import SidePanel from "./SidePanel.jsx";
import Analysis from "./Analysis.jsx";
import AlertPopup, { NotifyButton, useSound } from "./AlertPopup.jsx";
import Cost from "./Cost.jsx";
import { demoOps } from "./demoOps.js";
import { Compare, Runs, Timeline } from "./Tables.jsx";
import { api } from "./api.js";
import { STAGE_NAMES, demoView } from "./demo.js";
import { fromServer, opsMap, planFrom } from "./model.js";

/* 탭은 둘뿐이다. 운영 값, DR 판단, 승인은 모두 시연 화면 안에 있다. 시간표·회차 기록·구성 비교·분석은 옆 패널 아래 "기록"에서 연다. */
const TABS = [["demo", "시연 화면"], ["cost", "비용"]];
const DEMO_TABS = ["demo"];
const DEMO = new URLSearchParams(location.search).has("demo");

function Clock() {
  const [now, setNow] = useState(new Date());
  useEffect(() => { const t = setInterval(() => setNow(new Date()), 1000); return () => clearInterval(t); }, []);
  const kst = new Date(now.getTime() + 9 * 3600e3);
  return <span className="clock"><b>{now.toISOString().slice(11, 19)}</b> UTC <small>({kst.toISOString().slice(11, 19)} KST)</small></span>;
}

/* 5초마다 서버에서 값을 받아 온다. 20초 넘게 못 받으면 화면이 멈췄다고 알린다. */
function useServer() {
  const [data, setData] = useState({ state: null, events: [], lastRun: null, alerts: [], samples: {}, run: null });
  const samples = useRef({ at: 0, data: {} });
  const [stale, setStale] = useState(false);
  const [tick, setTick] = useState(0);
  const lastOk = useRef(Date.now());
  const refresh = useCallback(async () => {
    try {
      const [state, events, alerts, run] = await Promise.all([api("/api/state"), api("/api/events?limit=5"), api("/api/alerts"), api("/api/run")]);
      if (Date.now() - samples.current.at > 55000) {  // 추이는 1분마다 한 줄씩 늘어난다
        samples.current = { at: Date.now(), data: await api("/api/samples?hours=1") };
      }
      let lastRun = null;
      if (!state.active_run) {
        const all = (await api("/api/runs")).runs;
        lastRun = all.length ? all[all.length - 1] : null;
      }
      lastOk.current = Date.now();
      setData({ state, events, lastRun, alerts, samples: samples.current.data, run });
      setTick((n) => n + 1);
    } catch (e) { /* 서버가 꺼져 있으면 아래 경고가 뜬다 */ }
    setStale(Date.now() - lastOk.current > 20000);
  }, []);
  // 스크립트가 도는 동안은 출력이 바로 보이게 2초마다 받는다
  const fast = !!(data.run && data.run.running);
  useEffect(() => { refresh(); const t = setInterval(refresh, fast ? 2000 : 5000); return () => clearInterval(t); }, [refresh, fast]);
  return { ...data, stale, tick, refresh };
}

function StageBar({ stage, setStage }) {
  const [playing, setPlaying] = useState(false);
  useEffect(() => {
    if (!playing) return undefined;
    if (stage >= STAGE_NAMES.length - 1) { setPlaying(false); return undefined; }
    const t = setTimeout(() => setStage(stage + 1), 3500);
    return () => clearTimeout(t);
  }, [playing, stage, setStage]);
  useEffect(() => {
    const onKey = (e) => {
      if (e.key === "ArrowRight") { setPlaying(false); setStage((s) => Math.min(s + 1, STAGE_NAMES.length - 1)); }
      if (e.key === "ArrowLeft") { setPlaying(false); setStage((s) => Math.max(s - 1, 0)); }
    };
    document.addEventListener("keydown", onKey);
    return () => document.removeEventListener("keydown", onKey);
  }, [setStage]);
  return (
    <div id="stagebar">
      <span className="cap">예시 단계</span>
      <span id="stages">
        {STAGE_NAMES.map((name, i) => (
          <button key={name} className={i === stage ? "on" : ""} onClick={() => { setPlaying(false); setStage(i); }}>{i + 1} {name}</button>
        ))}
      </span>
      <button id="play" className={playing ? "on" : ""} onClick={() => { if (!playing) setStage(0); setPlaying(!playing); }}>
        {playing ? "멈춤" : "훈련 재생"}
      </button>
      <span className="mock">예시 데이터로 보는 중입니다. 실제 값은 주소에서 ?demo 를 빼면 나옵니다.</span>
    </div>
  );
}

/* 자체 계정 로그인. 나중에 Azure 로그인으로 바꾸면 이 화면은 쓰지 않는다. */
function Login({ onDone }) {
  const [name, setName] = useState("");
  const [password, setPassword] = useState("");
  const [error, setError] = useState("");
  const submit = async (e) => {
    e.preventDefault();
    try { await api("/api/login", "POST", { name, password }); setError(""); onDone(); } catch (err) { setError(err.message); }
  };
  return (
    <main className="login">
      <form onSubmit={submit}>
        <h2>DR Control Plane 로그인</h2>
        <label>이름<input value={name} onChange={(e) => setName(e.target.value)} autoComplete="username" autoFocus /></label>
        <label>비밀번호<input type="password" value={password} onChange={(e) => setPassword(e.target.value)} autoComplete="current-password" /></label>
        <button type="submit" disabled={!name || !password}>로그인</button>
        {error && <p className="fail">{error}</p>}
        <p className="dim">계정은 이 프로그램을 돌리는 기기에서 만든다: python run.py add-user 이름</p>
      </form>
    </main>
  );
}

function useSession() {
  const [session, setSession] = useState(null);
  const load = useCallback(() => api("/api/session").then(setSession).catch(() => setSession({ required: false, user: null })), []);
  useEffect(() => {
    load();
    window.addEventListener("drwatch-login", load);
    return () => window.removeEventListener("drwatch-login", load);
  }, [load]);
  const logout = async () => { await api("/api/logout", "POST", {}); load(); };
  return [session, load, logout];
}

function LiveApp() {
  const [session, reload, logout] = useSession();
  if (!session) return <main className="loading">값을 받아 오는 중</main>;
  if (session.required && !session.user) return <Login onDone={reload} />;
  return <Live user={session.user} logout={logout} />;
}

function Live({ user, logout }) {
  const [tab, setTab] = useState(location.hash.slice(1) || "demo");
  const server = useServer();
  const [soundOn, toggleSound] = useSound();
  useEffect(() => {
    const onHash = () => setTab(location.hash.slice(1) || "demo");
    window.addEventListener("hashchange", onHash);
    return () => window.removeEventListener("hashchange", onHash);
  }, []);
  const go = (name) => { location.hash = name; };
  const { state } = server;
  return (
    <>
      <Header tab={tab} go={go} links={state ? state.links : {}} sound={[soundOn, toggleSound]} user={user} logout={logout} />
      <AlertPopup alerts={server.alerts} soundOn={soundOn} onAck={server.refresh} go={go} user={user} />
      {state && state.snapshot && state.snapshot.inject && state.snapshot.inject.count > 0 && (
        <div id="injected" role="alert">장애 주입 중 (규칙 {state.snapshot.inject.count}/{state.snapshot.inject.total}). 훈련이 끝나면 오른쪽 "장애 주입 (훈련)" 칸에서 해제한다.</div>
      )}
      {server.stale && <div id="stale">화면이 멈췄다. 프로그램(python run.py)이 꺼졌는지 확인한다.</div>}
      {!state ? <main className="loading">값을 받아 오는 중</main>
        : tab === "timeline" ? <Timeline tick={server.tick} />
        : tab === "runs" ? <Runs state={state} tick={server.tick} refresh={server.refresh} />
        : tab === "compare" ? <Compare tick={server.tick} />
        : tab === "analysis" ? <Analysis tick={server.tick} />
        : tab === "cost" ? <Cost />
        : <Board vm={fromServer(state, server.events, server.lastRun)} run={server.run} refresh={server.refresh} user={user} />}
    </>
  );
}

function DemoApp() {
  const [stage, setStage] = useState(0);
  const [acked, setAcked] = useState(null);
  const [soundOn, toggleSound] = useSound();
  useEffect(() => { if (stage !== 1) setAcked(null); }, [stage]);
  const demo = demoOps(stage, acked);
  return (
    <>
      <Header tab="demo" go={() => {}} links={{}} only sound={[soundOn, toggleSound]} />
      <StageBar stage={stage} setStage={setStage} />
      <AlertPopup alerts={demo.alerts} soundOn={soundOn} onAck={() => setAcked("demo")} go={() => {}} readOnly />
      <Board vm={{ ...demoView(stage), snap: demo.snap, ops: opsMap(demo.snap), plan: planFrom(demo.snap, demoView(stage).cells) }} readOnly />
    </>
  );
}

/* 밝은 화면과 어두운 화면. 고른 것은 이 브라우저에 남는다. */
function useTheme() {
  const [theme, setTheme] = useState(document.documentElement.dataset.theme === "dark" ? "dark" : "light");
  const toggle = () => {
    const next = theme === "dark" ? "light" : "dark";
    document.documentElement.dataset.theme = next;
    try { localStorage.setItem("drwatch-theme", next); } catch (e) { /* 저장이 막혀 있어도 이번 화면에서는 바뀐다 */ }
    setTheme(next);
  };
  return [theme, toggle];
}

function Header({ tab, go, links, only, sound, user, logout }) {
  const [theme, toggleTheme] = useTheme();
  return (
    <header>
      <h1>DR Control Plane</h1>
      {TABS.filter(([id]) => !only || DEMO_TABS.includes(id)).map(([id, name]) => (
        <button key={id} className={`tabbtn ${id === tab ? "on" : ""}`} onClick={() => go(id)}>{name}</button>
      ))}
      <span className="links">
        {Object.entries(links).map(([name, url]) => <a key={name} href={url} target="_blank" rel="noopener">{name}</a>)}
      </span>
      {sound && <button className="theme" onClick={sound[1]} aria-pressed={sound[0]}>{sound[0] ? "경보 소리 켜짐" : "경보 소리 꺼짐"}</button>}
      <NotifyButton />
      {user && <button className="theme" onClick={logout} title="로그아웃">{user} 로그아웃</button>}
      <button className="theme" onClick={toggleTheme}>{theme === "dark" ? "밝은 화면" : "어두운 화면"}</button>
      <Clock />
    </header>
  );
}

function Board({ vm, run, readOnly, refresh, user }) {
  return (
    <main>
      <div id="left"><Diagram vm={vm} /><Legend /></div>
      <SidePanel vm={vm} run={run} readOnly={readOnly} refresh={refresh || (() => {})} user={user} />
    </main>
  );
}

export default function App() {
  return DEMO ? <DemoApp /> : <LiveApp />;
}
