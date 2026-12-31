import { useCallback, useEffect, useRef, useState } from "react";
import { api } from "./api.js";

const NAMES = { aws: "AWS", azure: "Azure" };
/* 서비스 색은 순서가 고정이다(1위부터 5위). "그 밖"은 회색. 색각 이상 구분과 대비는 검사 스크립트로 확인했다. */
const SERIES = ["var(--s1)", "var(--s2)", "var(--s3)", "var(--s4)", "var(--s5)"];
const money = (v, currency) => (v === null || v === undefined ? "-"
  : `${v.toLocaleString("ko-KR", { minimumFractionDigits: currency === "KRW" ? 0 : 2, maximumFractionDigits: currency === "KRW" ? 0 : 2 })} ${currency}`);
const when = (iso) => (iso ? `${iso.replace("T", " ").replace("Z", "")} UTC` : "아직 없음");

/* 전 기간 대비. 색만으로 뜻을 전하지 않게 화살표와 글자를 같이 쓴다. */
function Delta({ now, before }) {
  if (before === null || before === undefined || !before) return <span className="delta none">비교할 값 없음</span>;
  const pct = Math.round(((now - before) * 100) / before);
  const word = pct > 0 ? "늘었다" : pct < 0 ? "줄었다" : "같다";
  return <span className={`delta ${pct > 0 ? "up" : pct < 0 ? "down" : ""}`}>{pct > 0 ? "▲" : pct < 0 ? "▼" : "■"} {Math.abs(pct)}% {word}</span>;
}

function Tile({ label, value, sub, children }) {
  return (
    <div className="tilek">
      <div className="lb">{label}</div>
      <div className="vl">{value}</div>
      {sub && <div className="sb">{sub}</div>}
      {children}
    </div>
  );
}

/* 예산 사용률. 막대 하나와 숫자. */
function Budget({ used }) {
  const over = used > 100;
  return (
    <div className="budget" role="img" aria-label={`예산의 ${used}% 사용`}>
      <div className="track"><div className={`fill ${over ? "over" : ""}`} style={{ width: `${Math.min(used, 100)}%` }} /></div>
    </div>
  );
}

/* 눈금을 보기 좋은 숫자로 잡는다(1, 2, 2.5, 5의 10배수). 가장 위 눈금은 최댓값보다 크거나 같다. */
export function niceTicks(max, count = 4) {
  if (!(max > 0)) return [0, 1];
  const raw = max / count, pow = 10 ** Math.floor(Math.log10(raw));
  const step = [1, 2, 2.5, 5, 10].map((m) => m * pow).find((v) => v >= raw);
  const ticks = [];
  for (let v = 0; v < max + step - 1e-9; v += step) ticks.push(Math.round(v * 1e6) / 1e6);
  return ticks;
}

const axisLabel = (v, currency) => (currency === "KRW"
  ? (v >= 10000 ? `${(v / 10000).toLocaleString("ko-KR")}만` : v.toLocaleString("ko-KR"))
  : v.toLocaleString("ko-KR"));

/* 일별 비용. 서비스별로 쌓은 막대.
   가로축은 그 달의 1일부터 말일까지 하루도 빼지 않고 놓는다(비용이 없던 날은 빈 칸).
   세로축은 0에서 시작하고 눈금은 보기 좋은 숫자다. 통화가 다른 두 클라우드는 그림을 따로 그린다. */
function Daily({ c, month, today }) {
  const wrap = useRef(null);
  const [width, setWidth] = useState(600);
  const [hover, setHover] = useState(null);
  useEffect(() => {
    const ro = new ResizeObserver(([e]) => setWidth(Math.max(320, Math.floor(e.contentRect.width))));
    ro.observe(wrap.current);
    return () => ro.disconnect();
  }, []);

  const H = 260, L = 54, R = 10, T = 34, B = 30;
  const [y4, m2] = month.split("-").map(Number);
  const lastDay = new Date(y4, m2, 0).getDate();
  const byDay = Object.fromEntries(c.days.map((d) => [Number(d.day.slice(8)), d]));
  const todayDom = today.slice(0, 7) === month ? Number(today.slice(8)) : null;
  const ticks = niceTicks(Math.max(...c.days.map((d) => d.total), 0));
  const top = ticks[ticks.length - 1];
  const plotW = width - L - R, plotH = H - T - B;
  const step = plotW / lastDay;
  const bw = Math.max(3, Math.min(step - 3, 30));
  const y = (v) => T + plotH * (1 - v / top);
  const x = (dom) => L + (dom - 1) * step + (step - bw) / 2;
  const xTicks = [1, 5, 10, 15, 20, 25, lastDay];
  const unit = c.currency === "KRW" ? "원" : c.currency;
  // hover: {dom, k, name, color, value, y}. 막대의 색 조각 하나에 올리면 그 서비스 하나만 보여 준다
  // 설명 상자는 막대를 가리지 않게 옆에 둔다. 오른쪽 절반의 막대면 왼쪽에, 아니면 오른쪽에
  const TIP = 190;
  const tipLeft = !hover ? 0 : (x(hover.dom) + bw / 2 > L + plotW / 2 ? Math.max(0, x(hover.dom) - TIP - 10) : Math.min(width - TIP, x(hover.dom) + bw + 10));

  return (
    <div className="daily" ref={wrap}>
      <ul className="legend">
        {c.top.map((name, i) => <li key={name}><i style={{ background: SERIES[i] }} />{name}</li>)}
        <li><i style={{ background: "var(--s-rest)" }} />그 밖</li>
      </ul>
      <div className="plot" onMouseLeave={() => setHover(null)}>
        <svg width={width} height={H} role="img"
          aria-label={`${NAMES[c.cloud] || ""} ${month} 일별 비용, 서비스별로 쌓은 막대. 가로축 날짜, 세로축 ${unit}`}>
          <text x={L - 8} y={12} textAnchor="end" className="tick unit">{unit}</text>
          {ticks.map((t) => (
            <g key={t}>
              <line x1={L} x2={width - R} y1={y(t)} y2={y(t)} className={t === 0 ? "base" : "grid"} />
              <text x={L - 8} y={y(t) + 4} textAnchor="end" className="tick">{axisLabel(t, c.currency)}</text>
            </g>
          ))}
          {Array.from({ length: lastDay }, (_, k) => k + 1).map((dom) => {
            const d = byDay[dom];
            let acc = 0;
            const segs = d ? [...d.parts.map((v, k) => [v, SERIES[k], c.top[k]]), [d.rest, "var(--s-rest)", "그 밖"]].filter(([v]) => v > 0) : [];
            return (
              <g key={dom}>
                {segs.map(([v, color, name], k) => {
                  const y0 = y(acc), y1 = y(acc + v);
                  acc += v;
                  const last = k === segs.length - 1;
                  const h = Math.max(0, y0 - y1 - (last ? 0 : 2));   // 조각 사이 2px
                  const on = hover && hover.dom === dom && hover.name === name;
                  return (
                    <rect key={name} x={x(dom)} y={y1 + (last ? 0 : 2)} width={bw} height={h} fill={color} rx={last ? 2 : 0}
                      className={hover && !on ? "seg dimmed" : "seg"}
                      onMouseEnter={() => setHover({ dom, name, color, value: v, day: d.day, y: y1 + h / 2 })} />
                  );
                })}
                {todayDom === dom && <text x={x(dom) + bw / 2} y={T - 6} textAnchor="middle" className="tick">오늘</text>}
              </g>
            );
          })}
          {xTicks.map((dom) => (
            <g key={dom}>
              <line x1={L + (dom - 0.5) * step} x2={L + (dom - 0.5) * step} y1={H - B} y2={H - B + 4} className="base" />
              <text x={L + (dom - 0.5) * step} y={H - B + 17} textAnchor="middle" className="tick">{dom}일</text>
            </g>
          ))}
        </svg>
        {hover && (
          <div className="tipbox" style={{ left: tipLeft, top: Math.max(14, hover.y) }} role="status">
            <span className="tt">{hover.day}</span>
            <span><i style={{ background: hover.color }} />{hover.name}</span>
            <b>{money(hover.value, c.currency)}</b>
          </div>
        )}
      </div>
    </div>
  );
}

function Cloud({ cloud, c, st, month, today, past }) {
  if (!c) {
    return (
      <div className="block">
        <h3>{NAMES[cloud]}</h3>
        {st.error ? <p className="fail">조회 실패: {st.error}</p> : <p className="empty">받은 값이 없다. "지금 갱신"을 누른다.</p>}
      </div>
    );
  }
  return (
    <div className="block">
      <h3>{NAMES[cloud]} <small>마지막 조회 {when(st.at)}</small></h3>
      <div className="tiles">
        <Tile label={past ? "한 달 합계" : "이번 달 누적"} value={money(c.total, c.currency)}><Delta now={c.total} before={c.prev_same} /><div className="sb">{past ? "전월 전체" : "전월 같은 기간"} {money(c.prev_same, c.currency)}</div></Tile>
        {c.forecast !== null && <Tile label="월말 예상" value={money(c.forecast, c.currency)} sub={`${c.forecast_source}. 전월 전체 ${money(c.prev_total, c.currency)}`} />}
        <Tile label="예산" value={c.budget ? `${c.budget_used}%` : "미설정"} sub={c.budget ? `${money(c.budget, c.currency)} 중 ${money(c.total, c.currency)}` : "config.json의 cost.budget에 넣는다"}>
          {c.budget ? <Budget used={c.budget_used} /> : null}
        </Tile>
      </div>

      <h4>일별 비용</h4>
      <Daily c={{ ...c, cloud }} month={month} today={today} />

      <h4>서비스별</h4>
      <table className="list">
        <thead><tr><th>서비스</th><th className="num">비용</th><th className="num">비율</th><th>전월 대비</th></tr></thead>
        <tbody>
          {c.services.slice(0, 10).map((s) => (
            <tr key={s.name}>
              <td>{c.top.includes(s.name) && <i className="sw" style={{ background: SERIES[c.top.indexOf(s.name)] }} />}{s.name}</td>
              <td className="num">{money(s.amount, c.currency)}</td>
              <td className="num">{c.total ? Math.round((s.amount * 100) / c.total) : 0}%</td>
              <td>{s.prev === null ? <span className="delta none">지난달 없음</span> : <Delta now={s.amount} before={s.prev} />}</td>
            </tr>
          ))}
        </tbody>
      </table>
      {c.services.length > 10 && <p className="dim">그 밖에 {c.services.length - 10}개 서비스</p>}

      {c.groups.length > 0 && (
        <>
          <h4>리소스 그룹별</h4>
          <table className="list">
            <thead><tr><th>리소스 그룹</th><th className="num">비용</th><th className="num">비율</th></tr></thead>
            <tbody>{c.groups.slice(0, 8).map(([g, v]) => (
              <tr key={g}><td>{g}</td><td className="num">{money(v, c.currency)}</td><td className="num">{c.total ? Math.round((v * 100) / c.total) : 0}%</td></tr>
            ))}</tbody>
          </table>
        </>
      )}

      <h4>평소보다 많이 나온 날</h4>
      {c.spikes.length === 0 ? <p className="empty">없다.</p> : (
        <ul className="spikes">
          {c.spikes.map((s) => <li key={s.day}><b>{s.day}</b> {money(s.total, c.currency)}, 앞선 7일 평균의 {s.times}배. 가장 큰 서비스: {s.top}</li>)}
        </ul>
      )}
    </div>
  );
}

const CLOUD_COLOR = { aws: "var(--s1)", azure: "var(--s2)" };
const REGION = { "ap-northeast-2": "서울", "us-east-1": "버지니아 북부", krcentral: "한국 중부", koreacentral: "한국 중부",
  krsouth: "한국 남부", koreasouth: "한국 남부", global: "리전 없음 (전역 서비스 · 세금)" };
const regionName = (r) => (REGION[r] ? `${REGION[r]}${r === "global" ? "" : ` (${r})`}` : r);
const ym = (m) => `${Number(m.slice(0, 4))}년 ${Number(m.slice(5))}월`;

/* 두 클라우드를 더한 값. 환율이 있고 둘 다 값이 있으면 원으로, 아니면 있는 것만 통화 그대로 보여 준다. */
function both(data, krwKey, field) {
  const cb = data.combined;
  if (cb && cb[krwKey] !== null && cb[krwKey] !== undefined) return { text: money(cb[krwKey], "KRW"), only: "" };
  const have = ["aws", "azure"].filter((c) => data.clouds[c] && data.clouds[c][field] !== null && data.clouds[c][field] !== undefined);
  if (!have.length) return { text: "-", only: "" };
  return { text: have.map((c) => money(data.clouds[c][field], data.clouds[c].currency)).join(" + "),
    only: have.length === 1 ? `${NAMES[have[0]]}만 값이 있다` : "환율이 없어 통화별로 적었다" };
}

/* 월별 추세. 달마다 막대 하나, AWS와 Azure를 쌓는다. 통화가 달라서 환율(설정값)로 원으로 맞춘 그림이다.
   환율이 없으면 그림 없이 표만 보여 준다. 막대를 누르면 그 달로 바뀐다. */
function Monthly({ rows, month, pick }) {
  const wrap = useRef(null);
  const [width, setWidth] = useState(520);
  const [hover, setHover] = useState(null);
  useEffect(() => {
    const ro = new ResizeObserver(([e]) => setWidth(Math.max(300, Math.floor(e.contentRect.width))));
    ro.observe(wrap.current);
    return () => ro.disconnect();
  }, []);
  const drawable = rows.every((r) => r.aws === null || r.aws_krw !== null);
  const H = 230, L = 54, R = 10, T = 30, B = 28;
  const sum = (r) => (r.aws_krw || 0) + (r.azure || 0);
  const ticks = niceTicks(Math.max(...rows.map(sum), 0));
  const top = ticks[ticks.length - 1];
  const plotW = width - L - R, plotH = H - T - B, step = plotW / Math.max(rows.length, 1);
  const bw = Math.min(64, step * 0.55);
  const y = (v) => T + plotH * (1 - v / top);
  return (
    <div className="daily" ref={wrap}>
      <ul className="legend">
        <li><i style={{ background: CLOUD_COLOR.aws }} />AWS</li><li><i style={{ background: CLOUD_COLOR.azure }} />Azure</li>
      </ul>
      {drawable && (
        <div className="plot" onMouseLeave={() => setHover(null)}>
          <svg width={width} height={H} role="img" aria-label="월별 비용, 클라우드별로 쌓은 막대. 가로축 달, 세로축 원">
            <text x={L - 8} y={12} textAnchor="end" className="tick unit">원</text>
            {ticks.map((t) => (
              <g key={t}><line x1={L} x2={width - R} y1={y(t)} y2={y(t)} className={t === 0 ? "base" : "grid"} />
                <text x={L - 8} y={y(t) + 4} textAnchor="end" className="tick">{axisLabel(t, "KRW")}</text></g>
            ))}
            {rows.map((r, k) => {
              const x = L + k * step + (step - bw) / 2;
              const segs = [["aws", r.aws_krw, r.aws, "USD"], ["azure", r.azure, r.azure, "KRW"]].filter(([, v]) => v > 0);
              let acc = 0;
              return (
                <g key={r.month} className="mbar" onClick={() => pick(r.month)}>
                  {segs.map(([cloud, v, raw, cur], n) => {
                    const y0 = y(acc), y1 = y(acc + v);
                    acc += v;
                    const last = n === segs.length - 1;
                    const on = hover && hover.month === r.month && hover.cloud === cloud;
                    return <rect key={cloud} x={x} y={y1 + (last ? 0 : 2)} width={bw} height={Math.max(0, y0 - y1 - (last ? 0 : 2))} rx={last ? 2 : 0}
                      fill={CLOUD_COLOR[cloud]} className={hover && !on ? "seg dimmed" : "seg"}
                      onMouseEnter={() => setHover({ month: r.month, cloud, raw, cur, x: x + bw + 10, y: y1 })} />;
                  })}
                  <text x={x + bw / 2} y={y(sum(r)) - 6} textAnchor="middle" className="tick val">{sum(r) >= 10000 ? `${(Math.round(sum(r) / 1000) / 10).toLocaleString("ko-KR")}만` : sum(r).toLocaleString("ko-KR")}</text>
                  <text x={x + bw / 2} y={H - B + 17} textAnchor="middle" className={r.month === month ? "tick sel" : "tick"}>{Number(r.month.slice(5))}월</text>
                </g>
              );
            })}
          </svg>
          {hover && (
            <div className="tipbox" style={{ left: Math.min(width - 190, hover.x), top: Math.max(14, hover.y) }} role="status">
              <span className="tt">{ym(hover.month)}</span>
              <span><i style={{ background: CLOUD_COLOR[hover.cloud] }} />{NAMES[hover.cloud]}</span>
              <b>{money(hover.raw, hover.cur)}</b>
            </div>
          )}
        </div>
      )}
      <table className="list months">
        <thead><tr><th>달</th><th className="num">AWS</th><th className="num">Azure</th></tr></thead>
        <tbody>{[...rows].reverse().map((r) => (
          <tr key={r.month} className={r.month === month ? "sel" : ""}><td><button className="link" onClick={() => pick(r.month)}>{ym(r.month)}</button></td>
            <td className="num">{r.aws === null ? "-" : money(r.aws, "USD")}</td><td className="num">{r.azure === null ? "-" : money(r.azure, "KRW")}</td></tr>
        ))}</tbody>
      </table>
    </div>
  );
}

/* 리전별 비용. 가로 막대, 색은 클라우드. 막대 길이는 원으로 환산한 값끼리 견준다(환율이 없으면 같은 클라우드 안에서만). */
function Regions({ data }) {
  const rate = data.combined ? data.combined.rate : null;
  const rows = [];
  for (const cloud of ["aws", "azure"]) {
    const c = data.clouds[cloud];
    for (const [region, v] of (c ? c.regions : [])) rows.push({ cloud, region, v, cur: c.currency, size: c.currency === "USD" && rate ? v * rate : v, share: c.total ? v / c.total : 0 });
  }
  if (!rows.length) return <p className="empty">리전별 값이 없다. "지금 갱신"을 누르면 받는다.</p>;
  const max = Math.max(...rows.map((r) => (rate ? r.size : r.share)));
  return (
    <table className="list regions">
      <thead><tr><th>리전</th><th>비용</th><th className="num"></th></tr></thead>
      <tbody>{rows.map((r) => (
        <tr key={r.cloud + r.region}>
          <td><i className="sw" style={{ background: CLOUD_COLOR[r.cloud] }} />{NAMES[r.cloud]} {regionName(r.region)}</td>
          <td><div className="hbar2"><i style={{ width: `${Math.max(1, ((rate ? r.size : r.share) * 100) / max)}%`, background: CLOUD_COLOR[r.cloud] }} /></div></td>
          <td className="num">{money(r.v, r.cur)}</td>
        </tr>
      ))}</tbody>
    </table>
  );
}

/* 확인할 것: 조회 실패, 남은 자원, 비용 급증, 예산. 없으면 없다고 적는다. */
function attention(data) {
  const out = [];
  for (const cloud of ["aws", "azure"]) {
    const st = data.status[cloud] || {}, c = data.clouds[cloud];
    if (st.error) out.push({ kind: "bad", text: `${NAMES[cloud]} 비용 조회 실패`, sub: st.error });
    if (c && c.budget && c.budget_used >= 80) out.push({ kind: c.budget_used > 100 ? "bad" : "warn", text: `${NAMES[cloud]} 예산의 ${c.budget_used}% 사용`, sub: `${money(c.budget, c.currency)} 중 ${money(c.total, c.currency)}` });
    for (const s of (c ? c.spikes : [])) out.push({ kind: "warn", text: `${NAMES[cloud]} ${s.day} 비용 급증`, sub: `${money(s.total, c.currency)}, 앞선 7일 평균의 ${s.times}배. 가장 큰 서비스: ${s.top}` });
    const u = data.unused && data.unused[cloud];
    if (u && u.error) out.push({ kind: "bad", text: `${NAMES[cloud]} 남은 자원 조회 실패`, sub: u.error });
  }
  if (data.unused && data.unused.count > 0) out.unshift({ kind: "warn", text: `삭제 뒤 남은 자원 ${data.unused.count}개`, sub: "쓰지 않는데 요금이 나가는 자원이다", go: "unused" });
  return out;
}

function Unused({ u, filter }) {
  if (!u) return <div className="block"><h3>삭제 뒤 남은 자원</h3><p className="empty">조회한 적이 없다. "지금 갱신"을 누른다(라이브러리 방식에서만 된다).</p></div>;
  const rows = [];
  for (const cloud of ["aws", "azure"]) for (const k of ((u[cloud] || {}).kinds || [])) rows.push({ cloud, ...k });
  return (
    <div className="block">
      <h3>삭제 뒤 남은 자원 <small>{when(u.at)} 조회</small></h3>
      <p className="dim">어디에도 쓰이지 않는데 요금이 나가는 자원이다. 훈련 뒤 자원을 지우고 나서 0개인지 본다.
        AWS는 서울과 버지니아 북부, Azure는 {filter.length ? "우리 팀 리소스 그룹만" : "구독 전체를"} 본다.</p>
      {["aws", "azure"].map((cloud) => ((u[cloud] || {}).error ? <p key={cloud} className="fail">{NAMES[cloud]} 조회 실패: {u[cloud].error}</p> : null))}
      <table className="list unused">
        <thead><tr><th>클라우드</th><th>종류</th><th>어떤 상태</th><th className="num">개수</th></tr></thead>
        <tbody>{rows.map((r) => (
          <tr key={r.cloud + r.kind} className={r.items.length ? "has" : ""}>
            <td><i className="sw" style={{ background: CLOUD_COLOR[r.cloud] }} />{NAMES[r.cloud]}</td>
            <td>{r.kind}</td>
            <td>{r.what}{r.items.length ? <ul className="ids">{r.items.map((x) => <li key={x}>{x}</li>)}</ul> : null}</td>
            <td className="num"><b>{r.items.length}</b>개</td>
          </tr>
        ))}</tbody>
      </table>
    </div>
  );
}

const VIEWS = [["sum", "요약"], ["detail", "클라우드별 상세"], ["unused", "삭제 뒤 남은 자원"]];

/* 비용 탭. 옵스나우 연동 대신 두 클라우드의 비용 조회를 직접 읽는다.
   요약: 맨 위 줄에 큰 숫자 넷(이번 달, 월말 예상, 지난달, 확인할 것), 그 아래 추세와 확인할 것, 리전별과 클라우드별.
   자세한 표(서비스별, 리소스 그룹별)와 남은 자원 목록은 따로 넘겨 본다. */
export default function Cost() {
  const [data, setData] = useState(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [month, setMonth] = useState("");   // 비어 있으면 이번 달
  const [view, setView] = useState("sum");
  const load = useCallback(() => api(`/api/costs${month ? `?month=${month}` : ""}`).then(setData).catch((e) => setError(e.message)), [month]);
  useEffect(() => { load(); }, [load]);
  const refresh = async () => {
    setBusy(true); setError("");
    try { await api("/api/costs/refresh", "POST", {}); await load(); } catch (e) { setError(e.message); }
    setBusy(false);
  };
  if (!data) return <section className="page"><p className="empty">{error || "값을 받아 오는 중"}</p></section>;
  const cb = data.combined;
  const broken = ["aws", "azure"].some((cloud) => (data.status[cloud] || {}).error);
  const todo = attention(data);
  const mo = Number(data.month.slice(5));
  const span = data.last_day ? `${mo}월 1일 ~ ${Number(data.last_day.slice(8))}일` : `${mo}월`;   // 값이 들어온 마지막 날까지
  const total = both(data, "total_krw", "total"), forecast = both(data, "forecast_krw", "forecast"), prev = both(data, "prev_total_krw", "prev_total");
  return (
    <section className="page cost">
      <div className="costhead">
        <h2>{ym(data.month)} 비용</h2>
        <select className="monthpick" value={data.month} aria-label="볼 달 고르기" onChange={(e) => setMonth(e.target.value)}>
          {[...data.months].reverse().map((m) => <option key={m} value={m}>{ym(m)}</option>)}
        </select>
        <div className="subtabs" role="tablist">
          {VIEWS.map(([id, label]) => (
            <button key={id} role="tab" aria-selected={view === id} className={view === id ? "on" : ""} onClick={() => setView(id)}>
              {label}{id === "unused" && data.unused && data.unused.count > 0 ? ` ${data.unused.count}` : ""}</button>
          ))}
        </div>
        <button className="refresh" onClick={refresh} disabled={busy}>{busy ? "받는 중" : "지금 갱신"}</button>
      </div>
      {error && <p className="fail">{error}</p>}

      {view === "sum" && (
        <>
          <div className="kpis">
            <Tile label={span} value={total.text} sub={total.only}>
              {cb && <Delta now={cb.total_krw} before={cb.prev_same_krw} />}
              {cb && <div className="sb">{cb.prev_same_krw !== null ? `${data.past ? "전월 전체" : "전월 같은 기간"} ${money(cb.prev_same_krw, "KRW")}. ` : ""}1달러 = {cb.rate.toLocaleString("ko-KR")}원 (설정값)</div>}
            </Tile>
            {!data.past && <Tile label="월말 예상" value={forecast.text} sub={forecast.text === "-" ? "예측을 받지 못했다" : `AWS · Azure 공식 예측${forecast.only ? `. ${forecast.only}` : ""}`} />}
            <Tile label="지난달" value={prev.text} sub={prev.text === "-" ? "받은 값이 없다" : `전월 한 달 전체${prev.only ? `. ${prev.only}` : ""}`} />
            <Tile label="확인할 것" value={todo.length ? `${todo.length}건` : "없음"} sub="조회 실패, 남은 자원, 비용 급증, 예산" />
          </div>

          <div className="grid2">
            <div className="block">
              <h3>월별 추세 <small>막대를 누르면 그 달로 바뀐다</small></h3>
              <Monthly rows={data.monthly} month={data.month} pick={setMonth} />
            </div>
            <div className="block">
              <h3>확인할 것</h3>
              {todo.length === 0 ? <p className="empty">없다.</p> : (
                <ul className="todo">{todo.map((t, k) => (
                  <li key={k} className={t.kind}><b>{t.text}</b>{t.go && <button className="link" onClick={() => setView(t.go)}>보기</button>}<span>{t.sub}</span></li>
                ))}</ul>
              )}
            </div>
          </div>

          <div className="grid2">
            <div className="block">
              <h3>리전별 <small>{mo}월</small></h3>
              <Regions data={data} />
            </div>
            <div className="block">
              <h3>클라우드별 <button className="link" onClick={() => setView("detail")}>자세히</button></h3>
              <table className="list clouds">
                <thead><tr><th>클라우드</th><th className="num">{span}</th><th>전월 대비</th><th className="num">예산</th></tr></thead>
                <tbody>{["aws", "azure"].map((cloud) => {
                  const c = data.clouds[cloud];
                  return c ? (
                    <tr key={cloud}><td><i className="sw" style={{ background: CLOUD_COLOR[cloud] }} />{NAMES[cloud]}</td>
                      <td className="num">{money(c.total, c.currency)}</td><td><Delta now={c.total} before={c.prev_same} /></td>
                      <td className="num">{c.budget ? `${c.budget_used}%` : "미설정"}</td></tr>
                  ) : <tr key={cloud}><td>{NAMES[cloud]}</td><td colSpan="3" className="dim">이 달 값이 없다</td></tr>;
                })}</tbody>
              </table>
            </div>
          </div>
        </>
      )}

      {view === "detail" && (
        <div className="costs">
          {["aws", "azure"].map((cloud) => <Cloud key={cloud} cloud={cloud} c={data.clouds[cloud]} st={data.status[cloud] || {}} month={data.month} today={data.today} past={data.past} />)}
        </div>
      )}

      {view === "unused" && <Unused u={data.unused} filter={data.azure_filter} />}

      <details className="notice" open={broken}>
        <summary>{broken ? "조회에 실패한 곳이 있다" : "이 화면의 값에 대해"}</summary>
        <ul className="facts2">
          <li><b>기간</b> {data.past ? `${mo}월 한 달 전체.`
            : `${mo}월 1일부터 ${data.last_day ? `${Number(data.last_day.slice(8))}일` : "어제"}까지 쓴 비용. 오늘 쓴 비용은 내일 반영된다.`}</li>
          <li><b>갱신</b> {data.refresh_hours > 0 ? `${data.refresh_hours}시간마다 자동으로 새로 받는다. ` : ""}지금 받으려면 "지금 갱신"을 누른다(누를 때마다 AWS 조회 요금 약 0.02달러).</li>
          <li><b>Azure</b> {data.azure_filter.length ? `다른 팀과 같은 구독을 써서, 이름에 ${data.azure_filter.join(", ")}가 들어간 리소스 그룹의 비용만 더했다.`
            : "구독 전체의 비용이다. Azure 포털의 비용 분석과 같은 범위다. 같은 구독을 쓰는 다른 팀의 비용도 들어 있다."}</li>
          <li><b>합계</b> 통화가 달라서 달러를 환율(설정값{cb && cb.rate_note ? `: ${cb.rate_note}` : ""})로 원으로 바꿔 더했다. 클라우드별 값은 통화 그대로다.</li>
          <li><b>급증</b> 앞선 7일 평균의 {data.spike_ratio}배를 넘은 날이다(cost.spike_ratio로 바꾼다). 새로 생기면 경보 팝업으로도 알린다.</li>
          {["aws", "azure"].map((cloud) => ((data.status[cloud] || {}).error
            ? <li key={cloud} className="bad"><b>{NAMES[cloud]}</b> 조회 실패: {data.status[cloud].error}. 값은 마지막으로 받은 것이다.</li> : null))}
        </ul>
      </details>
    </section>
  );
}
