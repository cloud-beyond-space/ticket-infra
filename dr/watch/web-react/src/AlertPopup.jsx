import { useEffect, useRef, useState } from "react";
import { api } from "./api.js";
import { hms } from "./model.js";

const stored = (key, fallback) => { try { return localStorage.getItem(key) ?? fallback; } catch (e) { return fallback; } };
const store = (key, value) => { try { localStorage.setItem(key, value); } catch (e) { /* 저장이 막혀 있어도 이번 화면에서는 된다 */ } };

/* 소리 켜기·끄기. 고른 것은 이 브라우저에 남는다. */
export function useSound() {
  const [on, setOn] = useState(stored("drwatch-sound", "on") === "on");
  const toggle = () => { store("drwatch-sound", on ? "off" : "on"); setOn(!on); };
  return [on, toggle];
}

/* 짧은 경고음을 2초마다 낸다. 브라우저는 사용자가 화면을 한 번 누른 뒤에만 소리를 허용한다. */
function useBeep(active) {
  const ctx = useRef(null);
  useEffect(() => {
    if (!active) return undefined;
    const beep = () => {
      try {
        ctx.current = ctx.current || new (window.AudioContext || window.webkitAudioContext)();
        const osc = ctx.current.createOscillator(), gain = ctx.current.createGain();
        osc.frequency.value = 880; gain.gain.value = 0.15;
        osc.connect(gain); gain.connect(ctx.current.destination);
        osc.start(); osc.stop(ctx.current.currentTime + 0.25);
      } catch (e) { /* 소리가 막혀 있으면 팝업만 뜬다 */ }
    };
    beep();
    const t = setInterval(beep, 2000);
    return () => clearInterval(t);
  }, [active]);
}

export function NotifyButton() {
  const supported = typeof Notification !== "undefined";
  const [perm, setPerm] = useState(supported ? Notification.permission : "denied");
  if (!supported || perm === "granted") return null;
  return (
    <button className="theme" disabled={perm === "denied"} title="다른 창을 보고 있어도 경보가 보이게 한다"
      onClick={() => Notification.requestPermission().then(setPerm)}>
      {perm === "denied" ? "알림 막힘" : "알림 허용"}
    </button>
  );
}

/* 확인하지 않은 경보를 어느 탭에서든 가운데에 띄운다. 확인하면 다시 띄우지 않는다. */
export default function AlertPopup({ alerts, soundOn, onAck, go, readOnly, user }) {
  const open = (alerts || []).filter((a) => !a.acked_at);
  const [who, setWho] = useState(stored("drwatch-who", ""));
  const [error, setError] = useState("");
  const told = useRef(new Set());
  useBeep(open.length > 0 && soundOn);
  useEffect(() => {
    for (const a of open) {
      if (told.current.has(a.id)) continue;
      told.current.add(a.id);
      if (typeof Notification !== "undefined" && Notification.permission === "granted") {
        try { new Notification("DR Control Plane: 경보", { body: `${a.name} (${a.region})`, tag: `drwatch-${a.id}` }); } catch (e) { /* 알림이 막혀 있으면 팝업만 */ }
      }
    }
  }, [open]);
  if (open.length === 0) return null;
  const ack = async () => {
    store("drwatch-who", who);
    try {
      if (!readOnly) for (const a of open) await api(`/api/alerts/${a.id}/ack`, "POST", { who });
      setError(""); onAck();
    } catch (e) { setError(e.message); }
  };
  return (
    <div className="alertback">
      <div className="alertbox" role="alertdialog" aria-modal="true" aria-labelledby="alert-title">
        <h2 id="alert-title">경보 {open.length}개가 울렸다</h2>
        <ul>
          {open.map((a) => (
            <li key={a.id}><b>{a.name}</b> <span className="dim">{a.region}, {hms(a.ts)} UTC</span>
              {a.reason && <p>{a.reason}</p>}</li>
          ))}
        </ul>
        <p className="dim">확인을 누르면 팝업이 닫히고 확인한 시각이 기록된다. 판단 1~6번은 화면 가운데 "DR 판단" 상자와 오른쪽 칸에 나온다.</p>
        <div className="act">
          {user ? <span>확인하는 사람 <b>{user}</b></span>
            : <input value={who} onChange={(e) => setWho(e.target.value)} placeholder="확인한 사람" aria-label="확인한 사람" maxLength={40} autoFocus />}
          <button className="go" onClick={ack}>확인</button>
        </div>
        {error && <p className="fail">{error}</p>}
      </div>
    </div>
  );
}
