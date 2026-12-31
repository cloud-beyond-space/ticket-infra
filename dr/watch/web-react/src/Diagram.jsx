import { useEffect, useRef } from "react";
import { ApprovalBox, DrBox } from "./Panels.jsx";
import { ICONS } from "./icons.js";

/* 구성도는 1400×840 좌표로 그리고, 창 크기에 맞춰 통째로 줄이거나 늘린다. */
const W = 1400, H = 840;
const box = (x, y, w, h) => ({ left: x, top: y, width: w, height: h });
const Icon = ({ name }) => <img alt="" src={ICONS[name]} />;

const RANK = { green: 0, gray: 1, yellow: 2, red: 3 };
const worst = (...colors) => colors.reduce((a, b) => (RANK[b] > RANK[a] ? b : a));

/* 값이 바뀌면 한 번 번쩍인다. 처음 그릴 때는 번쩍이지 않는다. */
function useFlash(signature) {
  const seen = useRef({ sig: signature, n: 0 });
  if (seen.current.sig !== signature) seen.current = { sig: signature, n: seen.current.n + 1 };
  return seen.current.n;
}

function Group({ cls, at, label, icon, lx, bottom, live }) {
  return (
    <div className={`grp ${cls} ${live ? "live" : ""}`} style={box(...at)}>
      <span className={`gl ${bottom ? "b" : ""}`} style={lx ? { left: lx } : undefined}>
        {icon && <Icon name={icon} />}{label}
        {live !== undefined && <span className="live-tag">트래픽 받는 중</span>}
      </span>
    </div>
  );
}

const Planned = ({ children }) => <span className="plan"><i className="tag">예정</i>{children}</span>;
const Live = ({ children }) => <span className="plan live">{children}</span>;
/* 자원 칸에 얹는 운영 지표 한 줄. 마우스를 올리면 출처(DR 판단 N번, 모니터링 확인 순서 N번)와 기준이 나온다.
   색은 판단 스크립트 기준이나 모니터링팀 경보 상태를 따른다. 기준이 없는 값(plain)은 점을 찍지 않는다. */
const Op = ({ c, label }) => (c ? (
  <div className="dt op" title={`${c.basis}: ${c.why}\n${c.detail}`}><i className={`dot ${c.color}`} />{label} {c.color === "gray" ? "-" : c.text}</div>
) : null);
const CHECK_COLOR = { 정상: "green", 비정상: "red", "표본 없음": "gray" };

function Tile({ at, cls = "", icon, name, cell, noDot, children }) {
  const color = cell ? cell.color : "";
  const n = useFlash(cell ? cell.text : "");
  return (
    <div key={n} className={`tile ${cls} ${cls.includes("ctx") || cls.includes("planned") ? "" : color} ${n ? "flash" : ""}`} style={box(...at)}>
      <span className="ic"><Icon name={icon} /></span>
      <div className="tx">
        <div className="nm">{name}</div>
        {cell && <div className={`vl ${noDot ? "" : color}`}>{!noDot && <i className="dot" />}{cell.text}</div>}
        {cell && cell.detail && <div className="dt" title={cell.detail}>{cell.detail}</div>}
        {children}
      </div>
    </div>
  );
}

function Cluster({ at, icon, name, nodes, pods }) {
  const n = useFlash(nodes.text + pods.text);
  return (
    <div key={n} className={`tile ${worst(nodes.color, pods.color)} ${n ? "flash" : ""}`} style={box(...at)}>
      <span className="ic"><Icon name={icon} /></span>
      <div className="tx">
        <div className="nm">{name}</div>
        <div className="two">
          <div><div className="lab">노드 Ready/전체</div><div className={`vl ${nodes.color}`}><i className="dot" />{nodes.text}</div></div>
          <div><div className="lab">앱 파드 Ready/목표</div><div className={`vl ${pods.color}`}><i className="dot" />{pods.text}</div></div>
        </div>
        <div className="dt" title={pods.detail}>{pods.detail}</div>
      </div>
    </div>
  );
}

const POD = { run: "green", wait: "yellow", none: "none" };

function Worker({ at, azure, worker }) {
  const sig = worker.ghost || worker.pods.map((p) => p.name + p.state).join();
  const n = useFlash(sig);
  const cls = `worker ${azure ? "zw" : ""}`;
  if (worker.ghost) return <div className={`${cls} ghost`} style={box(...at)}>{worker.ghost}</div>;
  return (
    <div key={n} className={`${cls} ${n ? "flash" : ""}`} style={box(...at)}>
      <div className="wh">
        <b>{worker.title}</b><i className={`dot ${worker.color}`} />{worker.status}
        {worker.more > 0 && <span className="more">파드 {worker.pods.length + worker.more}개 중 {worker.pods.length}개</span>}
      </div>
      {worker.pods.map((p) => (
        <div key={p.name} className={`pod ${POD[p.state]}`}>
          <Icon name="pod" /><span>{p.name}</span>
          <span className="st">
            {p.state !== "none" && <i className={`dot ${POD[p.state]}`} />}{p.label}
            {p.order > 0 && <span className="ordn">{p.order}</span>}
          </span>
        </div>
      ))}
    </div>
  );
}

function Order({ at, title, order }) {
  return (
    <div className="ord" style={box(...at)}>
      <h4>{title}</h4>
      {order.rows.length
        ? order.rows.map((r) => (
          <div className="r" key={r.full || r.name}>
            <span className="ordn">{r.n}</span><b>{r.name}</b><span>{r.created}</span><span className={r.tone}>{r.ready}</span>
          </div>))
        : <div className="r one">{order.empty}</div>}
    </div>
  );
}

const EDGES = {
  dns: "M690 56V74H480V88", uCf: "M610 30H92V88", cfAlb: "M92 160V428",
  albW1: "M138 482H150V394H180", albW2: "M150 482V586H180",
  w1Rds: "M386 356H414", w1Redis: "M386 432H414", w2Data: "M386 560H402V356",
  uAgw: "M790 30H898V318", agwW1: "M952 377H978", agwW2: "M965 377V497H978",
  w1My: "M1188 377H1214", w2My: "M1188 497H1201V377",
  vpn: "M596 575H852", repl: "M606 636H794",
};

function edgeClasses(vm) {
  const aws = vm.path.aws, az = vm.path.azure;
  const inAws = aws === "flow" ? "flow" : "", inAz = az === "flow" ? "flow" : "";
  const z2 = vm.workers.z2.ghost ? "off" : inAz;
  return {
    dns: "dns", vpn: "vpn", repl: vm.replica === 1 ? "repl" : "stopped",
    uCf: aws, cfAlb: aws, albW1: inAws, albW2: vm.workers.a2.ghost ? "" : inAws, w1Rds: inAws, w1Redis: inAws,
    w2Data: vm.workers.a2.ghost ? "" : inAws,
    uAgw: az, agwW1: inAz, w1My: inAz, agwW2: z2, w2My: z2,
  };
}

export default function Diagram({ vm }) {
  const wrap = useRef(null), canvas = useRef(null);
  useEffect(() => {
    const fit = () => {
      const w = wrap.current.clientWidth, h = wrap.current.clientHeight;
      const k = Math.min(w / W, h / H);
      canvas.current.style.transform = `translate(${(w - W * k) / 2}px, ${(h - H * k) / 2}px) scale(${k})`;
    };
    const ro = new ResizeObserver(fit);
    ro.observe(wrap.current);
    fit();
    return () => ro.disconnect();
  }, []);

  const c = vm.cells, p = vm.plan, e = edgeClasses(vm), o = vm.ops || {};
  const userFlash = useFlash(vm.user.text);
  return (
    <div id="wrap" ref={wrap}>
      <div id="canvas" ref={canvas}>
        <Group cls="cloud" at={[12, 64, 588, 764]} icon="g_aws" label="AWS Cloud (Primary)" lx={104} live={vm.dns.side === "aws"} />
        <Group cls="region" at={[24, 168, 564, 648]} icon="g_region" label="서울 리전 (운영)" lx={96} />
        <Group cls="vpc" at={[36, 272, 540, 408]} icon="g_vpc" label="VPC" />
        {[["A", 296], ["B", 488]].map(([name, y]) => [
          <Group key={name} cls="azone" at={[162, y, 398, 180]} label={`가용 영역 ${name}`} />,
          <Group key={name + 1} cls="subnet" at={[172, y + 24, 222, 148]} label="프라이빗 서브넷 (앱)" />,
          <Group key={name + 2} cls="subnet" at={[410, y + 24, 144, 72]} label="" />,
          <Group key={name + 3} cls="subnet" at={[410, y + 100, 144, 72]} label="" />,
        ])}
        <Group cls="cloud azc" at={[800, 64, 588, 764]} label="Microsoft Azure (Warm standby)" lx={116} live={vm.dns.side === "azure"} />
        <Group cls="region azr" at={[812, 168, 564, 648]} label="Korea Central 리전 (DR)" lx={104} />
        <Group cls="vnet" at={[824, 272, 540, 408]} icon="g_vnet" label="VNet" />
        <Group cls="subnet zs" at={[836, 296, 124, 174]} label="AppGatewaySubnet" bottom />
        <Group cls="subnet zs" at={[836, 482, 124, 186]} label="GatewaySubnet" />
        <Group cls="subnet zs" at={[970, 296, 226, 266]} label="User Node Pool (전환 시 자동 확장)" />
        <Group cls="subnet zs" at={[970, 572, 226, 96]} label="System Node Pool" />
        <Group cls="subnet zs" at={[1206, 296, 146, 228]} label="MySQL 위임 서브넷" bottom />
        <Group cls="subnet zs" at={[1206, 536, 146, 132]} label="Private Endpoints" />

        <svg className="lines" viewBox={`0 0 ${W} ${H}`} aria-hidden="true">
          {Object.entries(EDGES).map(([id, d]) => (
            <g key={id} className={`edge ${e[id]}`}><path className="rail" d={d} /><path className="dots" d={d} /></g>
          ))}
          <text x="612" y="69">DNS 조회</text>
        </svg>

        <div key={userFlash} className={`user ${vm.user.color}`} style={box(610, 4, 180, 52)}>
          <Icon name="user" />
          <div>
            <div className="nm">사용자가 보는 것{o.cert_days && o.cert_days.color !== "gray" ? `, 인증서 ${o.cert_days.text}` : ""}</div>
            <div className={`vl ${vm.user.color}`}><i className="dot" />{vm.user.text} <small className="dt">{vm.user.detail}</small></div>
          </div>
        </div>

        <Tile at={[36, 88, 184, 72]} icon="cf" name="CloudFront" cell={vm.cf}><Op c={o.cf_5xx} label="오류율" /></Tile>
        <Tile at={[372, 88, 216, 72]} icon="r53" name="Route 53" noDot
          cell={{ text: vm.dns.side ? `${vm.dns.side === "aws" ? "AWS" : "Azure"}로 응답` : "판정 불가", color: c.r53.color, detail: o.r53_checks && o.r53_checks.states ? "" : (vm.dns.ip ? `DNS ${vm.dns.ip}` : "") }}>
          {o.r53_checks && o.r53_checks.states && (
            <div className="dt op" title={`${o.r53_checks.basis}: ${o.r53_checks.why}\n${o.r53_checks.detail}`}>
              {Object.entries(o.r53_checks.states).map(([name, st]) => <span key={name} className="hc"><i className={`dot ${CHECK_COLOR[st]}`} />{name}</span>)}
            </div>
          )}
          <div className="dt"><i className={`dot ${c.r53.color}`} />헬스 {c.r53.text}{c.r53.detail ? `, ${c.r53.detail}` : ""}</div>
        </Tile>

        <Cluster at={[172, 188, 290, 74]} icon="eks" name="Amazon EKS" nodes={c.eks_nodes} pods={c.eks_pods} />
        <Tile at={[42, 410, 100, 144]} cls="v" icon="alb" name="ALB 대상" cell={c.alb}><Op c={o.alb_5xx_pct} label="5xx" /><Op c={o.alb_p95} label="p95" /></Tile>
        <Tile at={[414, 324, 136, 64]} cls="s" icon="rds" name="RDS 주 DB" cell={{ ...c.rds, detail: "" }}>
          <Op c={o.rds_cpu} label="CPU" /><Op c={o.rds_conn} label="연결" />
        </Tile>
        <div className="gap" style={box(172, 264, 290, 16)}><Op c={o.restarts} label="EKS 파드 재시작" /></div>
        <Tile at={[414, 400, 136, 64]} cls="s planned" icon="cache" name="Redis 기본"><Planned>상태</Planned></Tile>
        <Tile at={[414, 516, 136, 64]} cls="s ctx" icon="rds" name="RDS 대기"><div className="dt">Multi-AZ 예비</div></Tile>
        <Tile at={[414, 592, 136, 64]} cls="s planned" icon="cache" name="Redis 복제본"><Planned>상태</Planned></Tile>
        <div className="bare" style={box(562, 558, 34, 34)}><Icon name="vgw" /></div>
        <Worker at={[180, 338, 206, 114]} worker={vm.workers.a1} />
        <Worker at={[180, 530, 206, 114]} worker={vm.workers.a2} />
        <Order at={[36, 692, 540, 112]} title="EKS 파드가 만들어진 순서" order={vm.orderA} />

        <Cluster at={[960, 188, 290, 74]} icon="aks" name="AKS" nodes={c.aks_nodes} pods={c.aks_pods} />
        <Tile at={[844, 318, 108, 126]} cls="v" icon="agw" name="App Gateway" cell={c.appgw} />
        <Tile at={[852, 530, 92, 90]} cls="v ctx" icon="vpn" name="VPN Gateway" />
        <Tile at={[978, 598, 210, 60]} cls="ctx" icon="aks" name="System 01 (1대 고정)"><div className="dt">CoreDNS, AGIC, Argo CD</div></Tile>
        <Tile at={[1214, 320, 130, 150]} cls="v" icon="mysql" name="Azure MySQL" cell={c.mysql}><Live>{p.ro}</Live></Tile>
        <Tile at={[1214, 560, 130, 96]} cls="v planned" icon="aredis" name="Managed Redis"><Planned>상태</Planned></Tile>
        <Worker at={[978, 322, 210, 110]} azure worker={vm.workers.z1} />
        <Worker at={[978, 442, 210, 110]} azure worker={vm.workers.z2} />
        <Order at={[824, 692, 540, 112]} title="AKS 파드가 만들어진 순서" order={vm.orderZ} />

        <div className="gap card" style={box(612, 290, 176, 72)}>
          <div className="bt"><b>교차 헬스 체크</b></div>
          <div className="row"><span>AWS → Azure</span><b className={p.hc1 === "실패" ? "bad" : ""}>{p.hc1}</b></div>
          <div className="row"><span>Azure → AWS</span><b className={p.hc2 === "실패" ? "bad" : ""}>{p.hc2}</b></div>
        </div>
        <div className="gap" style={box(600, 536, 200, 18)}><div className="ttl">Site-to-Site VPN</div></div>
        <div className="gap" style={box(600, 582, 200, 26)}><Live>{p.vpn}</Live></div>
        <div className="gap" style={box(600, 612, 200, 18)}>
          <div className="ttl">DB 복제 <small>{vm.replica === null ? "ReplicaRunning 지표 없음" : `ReplicaRunning ${vm.replica}`}</small></div>
        </div>
        <div className="gap" style={box(590, 642, 220, 26)}><Live>{p.lag}</Live></div>
        <DrBox snap={vm.snap} at={box(606, 92, 188, 190)} />
        <ApprovalBox snap={vm.snap} at={box(606, 372, 188, 150)} />
      </div>
    </div>
  );
}

export function Legend() {
  return (
    <div id="legend">
      <span><i className="dot green" />정상</span>
      <span><i className="dot gray" />없음·대기·조회 안 됨</span>
      <span><i className="dot yellow" />작업 중·복제본</span>
      <span><i className="dot red" />비정상</span>
      <span><i className="sw" />사용자 트래픽</span>
      <span><i className="sw x" />끊긴 경로</span>
      <span><i className="sw r" />DB 복제</span>
      <span><i className="sw d" />DNS 조회</span>
      <span><i className="tag">예정</i>점선은 아직 수집하지 않는 값</span>
      <span>값에 마우스를 올리면 어느 판단에 쓰이는지 보인다</span>
    </div>
  );
}
