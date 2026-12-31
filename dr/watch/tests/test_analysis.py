import os
import tempfile
import unittest
from types import SimpleNamespace

from drwatch import analysis
from drwatch.store import Store

CFG = {"service": {"host": "ticket.example.com", "azure_ips": ["20.1.2.3"]},
       "aws": {"rds_instance": "team-db-main", "eks_cluster": "team-db-main-eks"},
       "azure": {"resource_group": "Team-rg"}}


def run(run_id, strategy="웜", ended="2026-12-18T05:20:00Z", phases=None):
    return {"id": run_id, "strategy": strategy, "n": run_id, "started": "2026-12-18T05:00:00Z", "ended": ended,
            "phases": phases or {}, "rpo": 12, "lost": 0, "dup": 0, "note": ""}


class FakeClient:
    def __init__(self, stop_reason="end_turn", text="요약\n잘 끝났다."):
        self.sent = None
        reply = SimpleNamespace(stop_reason=stop_reason, model="claude-opus-5-6",
                                content=[SimpleNamespace(type="thinking"), SimpleNamespace(type="text", text=text)])
        create = lambda **kw: (setattr(self, "sent", kw), reply)[1]
        self.beta = SimpleNamespace(messages=SimpleNamespace(create=create))


class Mask(unittest.TestCase):
    def test_names_ips_and_account_numbers_are_hidden(self):
        out = analysis.mask("TEAM-DB-MAIN-EKS 와 team-db-main, ticket.example.com 10.0.3.7 계정 123456789012", CFG)
        self.assertEqual(out, "<aws.eks_cluster> 와 <aws.rds_instance>, <service.host> <ip> 계정 <계정>")


class Payload(unittest.TestCase):
    def test_previous_keeps_only_finished_runs_of_same_strategy(self):
        phases = {"T6": {"ts": "2026-12-18T05:10:00Z", "source": "지표"}, "T0": {"ts": "2026-12-18T05:01:00Z", "source": "수동"}}
        runs_ = [run(1), run(2, strategy="파일럿"), run(3, ended=None), run(4, phases=phases)]
        events = [{"id": 1, "ts": "2026-12-18T05:02:00Z", "key": "rds", "label": "RDS", "old": "살아 있음", "new": "없음"}]
        p = analysis.build_payload(runs_[3], events, runs_, {"T0": "T0 주입"})
        self.assertEqual([r["n"] for r in p["previous"]], [1])
        self.assertEqual(p["computed"]["rto_total"], 540)
        self.assertEqual(list(p["phases"]), ["T0", "T6"])
        self.assertEqual(p["events"], [{"ts": "2026-12-18T05:02:00Z", "what": "RDS", "old": "살아 있음", "new": "없음"}])


class Analyze(unittest.TestCase):
    def test_sends_masked_record_and_returns_text(self):
        client = FakeClient()
        out = analysis.analyze(CFG, {"note": "team-db-main 재시작"}, client)
        self.assertEqual(out, {"text": "요약\n잘 끝났다.", "model": "claude-opus-5-6", "masked": True})
        body = client.sent["messages"][0]["content"]
        self.assertIn("<aws.rds_instance> 재시작", body)
        self.assertNotIn("team-db-main", body)
        self.assertEqual(client.sent["model"], "claude-opus-5-6")

    def test_mask_can_be_turned_off_and_model_changed(self):
        client = FakeClient()
        cfg = {**CFG, "ai": {"mask": False, "model": "claude-haiku-5-5"}}
        out = analysis.analyze(cfg, {"note": "team-db-main"}, client)
        self.assertIn("team-db-main", client.sent["messages"][0]["content"])
        self.assertEqual((client.sent["model"], out["masked"]), ("claude-haiku-5-5", False))

    def test_refusal_and_empty_answer_are_errors(self):
        with self.assertRaises(analysis.AnalysisError):
            analysis.analyze(CFG, {}, FakeClient(stop_reason="refusal"))
        with self.assertRaises(analysis.AnalysisError):
            analysis.analyze(CFG, {}, FakeClient(text=" "))


    def test_missing_login_is_a_readable_error(self):
        client = FakeClient()  # 로그인이 없을 때 SDK가 내는 오류를 흉내 낸다. 진짜 요청은 보내지 않는다
        def create(**kw):
            raise TypeError('"Could not resolve authentication method. Expected one of api_key, auth_token"')
        client.beta.messages.create = create
        with self.assertRaises(analysis.AnalysisError) as caught:
            analysis.analyze(CFG, {}, client)
        self.assertIn("ant auth login", str(caught.exception))


class StoreAnalysis(unittest.TestCase):
    def test_one_analysis_per_run_and_deleted_with_run(self):
        folder = tempfile.mkdtemp()
        store = Store(os.path.join(folder, "t.sqlite3"))
        run_id = store.start_run("웜", 1, "2026-12-18T05:00:00Z")
        store.add_events([{"ts": t, "key": "rds", "label": "RDS", "old": "a", "new": "b"}
                          for t in ("2026-12-18T04:59:00Z", "2026-12-18T05:05:00Z", "2026-12-18T05:30:00Z")])
        self.assertEqual([e["ts"] for e in store.events_between("2026-12-18T05:00:00Z", "2026-12-18T05:20:00Z")],
                         ["2026-12-18T05:05:00Z"])
        store.save_analysis(run_id, "2026-12-18T06:00:00Z", {"text": "처음", "model": "m", "masked": True})
        store.save_analysis(run_id, "2026-12-18T06:05:00Z", {"text": "다시", "model": "m", "masked": True})
        self.assertEqual(store.analysis(run_id)["text"], "다시")
        store.delete_run(run_id)
        self.assertIsNone(store.analysis(run_id))
        store.db.close()


if __name__ == "__main__":
    unittest.main()
