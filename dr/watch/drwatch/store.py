"""시간표, 회차, 승인·경보 확인 기록, 최근 24시간 추이, 비용을 SQLite 파일 하나에 저장한다.

지표 저장소가 아니다. 추이는 서울 CloudWatch를 못 읽게 됐을 때 장애 직전 값을 보려고 24시간만 둔다."""
import json
import sqlite3
import threading

SCHEMA = """
CREATE TABLE IF NOT EXISTS events (id INTEGER PRIMARY KEY, ts TEXT, key TEXT, label TEXT, old TEXT, new TEXT);
CREATE TABLE IF NOT EXISTS runs (id INTEGER PRIMARY KEY, strategy TEXT, n INTEGER, started TEXT, ended TEXT,
  phases TEXT DEFAULT '{}', rpo REAL, lost INTEGER, dup INTEGER, note TEXT DEFAULT '');
CREATE TABLE IF NOT EXISTS analyses (run_id INTEGER PRIMARY KEY, ts TEXT, model TEXT, masked INTEGER, text TEXT);
CREATE TABLE IF NOT EXISTS samples (ts TEXT, key TEXT, value REAL);
CREATE INDEX IF NOT EXISTS samples_key_ts ON samples (key, ts);
CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE IF NOT EXISTS approvals (id TEXT PRIMARY KEY, step TEXT, name TEXT, asked_at TEXT, approved_at TEXT,
  approved_by TEXT, target_min REAL, script TEXT);
CREATE TABLE IF NOT EXISTS alerts (id INTEGER PRIMARY KEY, ts TEXT, name TEXT, region TEXT, reason TEXT,
  acked_at TEXT, acked_by TEXT);
CREATE TABLE IF NOT EXISTS cost_groups (day TEXT, cloud TEXT, grp TEXT, amount REAL, currency TEXT,
  PRIMARY KEY (day, cloud, grp));
CREATE TABLE IF NOT EXISTS cost_regions (day TEXT, cloud TEXT, region TEXT, amount REAL, currency TEXT,
  PRIMARY KEY (day, cloud, region));
CREATE TABLE IF NOT EXISTS launches (id INTEGER PRIMARY KEY, kind TEXT, started_at TEXT, started_by TEXT,
  forced INTEGER, reason TEXT, log_path TEXT, ended_at TEXT, exit_code INTEGER);
CREATE TABLE IF NOT EXISTS users (name TEXT PRIMARY KEY, salt TEXT, hash TEXT);
CREATE TABLE IF NOT EXISTS costs (day TEXT, cloud TEXT, service TEXT, amount REAL, currency TEXT,
  PRIMARY KEY (day, cloud, service));
"""


class Store:
    def __init__(self, path):
        self.lock = threading.Lock()
        self.db = sqlite3.connect(path, check_same_thread=False)
        self.db.row_factory = sqlite3.Row
        self.db.executescript(SCHEMA)

    def _exec(self, sql, args=()):
        with self.lock:
            cur = self.db.execute(sql, args)
            self.db.commit()
            return cur

    def add_events(self, events):
        for e in events:
            self._exec("INSERT INTO events (ts,key,label,old,new) VALUES (?,?,?,?,?)",
                       (e["ts"], e["key"], e["label"], e["old"], e["new"]))

    def events(self, limit=300):
        rows = self._exec("SELECT * FROM events ORDER BY id DESC LIMIT ?", (limit,)).fetchall()
        return [dict(r) for r in rows]

    def events_between(self, start, end):
        rows = self._exec("SELECT * FROM events WHERE ts>=? AND ts<=? ORDER BY id LIMIT 500", (start, end)).fetchall()
        return [dict(r) for r in rows]

    def _run(self, row):
        r = dict(row)
        r["phases"] = json.loads(r["phases"] or "{}")
        return r

    def runs(self):
        return [self._run(r) for r in self._exec("SELECT * FROM runs ORDER BY id").fetchall()]

    def run(self, run_id):
        row = self._exec("SELECT * FROM runs WHERE id=?", (run_id,)).fetchone()
        return self._run(row) if row else None

    def active_run(self):
        row = self._exec("SELECT * FROM runs WHERE ended IS NULL ORDER BY id DESC LIMIT 1").fetchone()
        return self._run(row) if row else None

    def start_run(self, strategy, n, ts):
        return self._exec("INSERT INTO runs (strategy,n,started) VALUES (?,?,?)", (strategy, n, ts)).lastrowid

    def set_phase(self, run_id, phase, ts, source):
        r = self.run(run_id)
        if not r:
            return False
        if ts:
            r["phases"][phase] = {"ts": ts, "source": source}
        else:
            r["phases"].pop(phase, None)
        self._exec("UPDATE runs SET phases=? WHERE id=?", (json.dumps(r["phases"]), run_id))
        return True

    def update_run(self, run_id, fields):
        allowed = {k: fields[k] for k in ("ended", "rpo", "lost", "dup", "note") if k in fields}
        for k, v in allowed.items():
            self._exec(f"UPDATE runs SET {k}=? WHERE id=?", (v, run_id))

    def delete_run(self, run_id):
        self._exec("DELETE FROM runs WHERE id=?", (run_id,))
        self._exec("DELETE FROM analyses WHERE run_id=?", (run_id,))

    def save_analysis(self, run_id, ts, result):
        """회차마다 마지막 분석 하나만 둔다."""
        self._exec("INSERT OR REPLACE INTO analyses (run_id,ts,model,masked,text) VALUES (?,?,?,?,?)",
                   (run_id, ts, result["model"], int(result["masked"]), result["text"]))

    def analysis(self, run_id):
        row = self._exec("SELECT * FROM analyses WHERE run_id=?", (run_id,)).fetchone()
        return dict(row) if row else None

    # 추이(최근 24시간). 숫자 지표만 1분마다 넣는다
    def add_samples(self, ts, values, keep_before):
        with self.lock:
            self.db.executemany("INSERT INTO samples (ts,key,value) VALUES (?,?,?)",
                                [(ts, k, float(v)) for k, v in values.items() if v is not None])
            self.db.execute("DELETE FROM samples WHERE ts<?", (keep_before,))
            self.db.commit()

    def samples(self, since):
        out = {}
        for r in self._exec("SELECT ts,key,value FROM samples WHERE ts>=? ORDER BY ts", (since,)).fetchall():
            out.setdefault(r["key"], []).append([r["ts"], r["value"]])
        return out

    # 설정(승인 단계별 목표 분 등)
    def settings(self):
        return {r["key"]: json.loads(r["value"]) for r in self._exec("SELECT * FROM settings").fetchall()}

    def set_setting(self, key, value):
        self._exec("INSERT OR REPLACE INTO settings (key,value) VALUES (?,?)", (key, json.dumps(value)))

    # 승인 기록
    def add_approval(self, p, approved_at, who, target_min):
        self._exec("INSERT OR REPLACE INTO approvals (id,step,name,asked_at,approved_at,approved_by,target_min,script)"
                   " VALUES (?,?,?,?,?,?,?,?)",
                   (p["id"], p["step"], p["name"], p["asked_at"], approved_at, who, target_min, p["script"]))

    def approvals(self, limit=30):
        return [dict(r) for r in self._exec("SELECT * FROM approvals ORDER BY approved_at DESC LIMIT ?",
                                            (limit,)).fetchall()]

    # 경보 기록
    def add_alert(self, ts, name, region, reason):
        return self._exec("INSERT INTO alerts (ts,name,region,reason) VALUES (?,?,?,?)",
                          (ts, name, region, reason)).lastrowid

    def alerts(self, limit=50):
        return [dict(r) for r in self._exec("SELECT * FROM alerts ORDER BY id DESC LIMIT ?", (limit,)).fetchall()]

    def ack_alert(self, alert_id, ts, who):
        cur = self._exec("UPDATE alerts SET acked_at=?, acked_by=? WHERE id=? AND acked_at IS NULL",
                         (ts, who, alert_id))
        return cur.rowcount > 0

    # 화면에서 시작한 전환·복귀 실행 기록
    def add_launch(self, kind, started_at, who, forced, reason, log_path):
        return self._exec("INSERT INTO launches (kind,started_at,started_by,forced,reason,log_path) VALUES (?,?,?,?,?,?)",
                          (kind, started_at, who, int(bool(forced)), reason, log_path)).lastrowid

    def end_launch(self, launch_id, ended_at, exit_code):
        self._exec("UPDATE launches SET ended_at=?, exit_code=? WHERE id=?", (ended_at, exit_code, launch_id))

    def launches(self, limit=10):
        return [dict(r) for r in self._exec("SELECT * FROM launches ORDER BY id DESC LIMIT ?", (limit,)).fetchall()]

    # 로그인 계정. 비밀번호는 해시만 둔다
    def save_user(self, name, salt, digest):
        self._exec("INSERT OR REPLACE INTO users (name,salt,hash) VALUES (?,?,?)", (name, salt, digest))

    def user(self, name):
        row = self._exec("SELECT * FROM users WHERE name=?", (name,)).fetchone()
        return dict(row) if row else None

    def user_names(self):
        return [r["name"] for r in self._exec("SELECT name FROM users ORDER BY name").fetchall()]

    def delete_user(self, name):
        return self._exec("DELETE FROM users WHERE name=?", (name,)).rowcount > 0

    # 비용
    def replace_costs(self, cloud, since, rows):
        """그 클라우드의 since 이후 값을 새로 받은 것으로 바꾼다."""
        with self.lock:
            self.db.execute("DELETE FROM costs WHERE cloud=? AND day>=?", (cloud, since))
            self.db.executemany("INSERT OR REPLACE INTO costs (day,cloud,service,amount,currency) VALUES (?,?,?,?,?)",
                                [(r["day"], cloud, r["service"], r["amount"], r["currency"]) for r in rows])
            self.db.commit()

    def replace_cost_groups(self, cloud, since, rows):
        with self.lock:
            self.db.execute("DELETE FROM cost_groups WHERE cloud=? AND day>=?", (cloud, since))
            self.db.executemany("INSERT OR REPLACE INTO cost_groups (day,cloud,grp,amount,currency) VALUES (?,?,?,?,?)",
                                [(r["day"], cloud, r["grp"], r["amount"], r["currency"]) for r in rows])
            self.db.commit()

    def replace_cost_regions(self, cloud, since, rows):
        with self.lock:
            self.db.execute("DELETE FROM cost_regions WHERE cloud=? AND day>=?", (cloud, since))
            self.db.executemany("INSERT OR REPLACE INTO cost_regions (day,cloud,region,amount,currency) VALUES (?,?,?,?,?)",
                                [(r["day"], cloud, r["region"], r["amount"], r["currency"]) for r in rows])
            self.db.commit()

    def cost_regions(self, since):
        return [dict(r) for r in self._exec("SELECT * FROM cost_regions WHERE day>=? ORDER BY day", (since,)).fetchall()]

    def cost_groups(self, since):
        return [dict(r) for r in self._exec("SELECT * FROM cost_groups WHERE day>=? ORDER BY day", (since,)).fetchall()]

    def cost_months(self):
        return [r[0] for r in self._exec("SELECT DISTINCT substr(day,1,7) FROM costs ORDER BY 1").fetchall()]

    def costs(self, since):
        return [dict(r) for r in self._exec("SELECT * FROM costs WHERE day>=? ORDER BY day", (since,)).fetchall()]
