import os
import subprocess
import tempfile
import time
import unittest

from drwatch import approval, drcheck
from drwatch.store import Store

LIB = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))),
                   "infra-repo", "dr", "approval-lib.sh")


class Files(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.conf = {"approval_dir": self.dir}

    def write_pending(self, **over):
        fields = {"ID": "20261229T030000Z-promote_azure", "STEP": "promote_azure", "IRREVERSIBLE": "1",
                  "SCRIPT": "failover.sh", "STRATEGY": "warm", "ASKED_AT": "2026-12-29T03:00:00Z",
                  "LABEL": "Azure 승격(read_only OFF)과 backend 증설을 진행할까?"}
        fields.update(over)
        with open(os.path.join(self.dir, "pending.env"), "w", encoding="utf-8") as f:
            f.write("".join(f"{k}={v}\n" for k, v in fields.items()))

    def test_기다리는_질문이_없으면_None(self):
        self.assertIsNone(approval.pending(self.conf))
        self.assertIsNone(approval.pending({}))
        self.assertIsNone(approval.approve(self.conf, "x", "팀장"))

    def test_질문을_읽는다(self):
        self.write_pending()
        p = approval.pending(self.conf)
        self.assertEqual((p["step"], p["name"], p["major"], p["irreversible"]), ("promote_azure", "Azure DB 승격", True, True))
        self.assertIn("=", "LABEL=" + p["label"])  # 질문 글 안의 글자는 그대로

    def test_ID가_맞을_때만_승인_파일을_쓴다(self):
        self.write_pending()
        self.assertIsNone(approval.approve(self.conf, "20261229T030000Z-declare", "팀장"))
        self.assertEqual(os.listdir(self.dir), ["pending.env"])
        done = approval.approve(self.conf, "20261229T030000Z-promote_azure", "팀장\n줄바꿈")
        self.assertEqual(done["step"], "promote_azure")
        with open(os.path.join(self.dir, "approved-20261229T030000Z-promote_azure"), encoding="utf-8") as f:
            self.assertEqual(f.read(), "팀장 줄바꿈\n")

    def test_경로로_쓰일_수_있는_ID는_받지_않는다(self):
        self.write_pending(ID="../../x")
        self.assertIsNone(approval.pending(self.conf))

    def test_승인_기록과_목표_시간_저장(self):
        store = Store(":memory:")
        store.set_setting("approval_targets", {"declare": 1, "promote_azure": 2.5})
        self.assertEqual(store.settings()["approval_targets"]["promote_azure"], 2.5)
        self.write_pending()
        p = approval.pending(self.conf)
        store.add_approval(p, "2026-12-29T03:01:00Z", "팀장", 2.5)
        row = store.approvals()[0]
        self.assertEqual((row["step"], row["approved_by"], row["target_min"]), ("promote_azure", "팀장", 2.5))


@unittest.skipUnless(os.path.isfile(LIB) and drcheck.find_bash({}), "approval-lib.sh 또는 bash가 없다")
class WithScript(unittest.TestCase):
    """DR 스크립트의 confirm()을 실제 bash로 돌려 화면 승인과 터미널 입력 양쪽을 확인한다. 클라우드는 건드리지 않는다."""

    def run_confirm(self, stdin):
        self.dir = tempfile.mkdtemp()
        script = ('LOG_DIR="$1"; STRATEGY=warm; log() { echo "LOG: $*"; }; . "$2"; '
                  'if confirm promote_azure 1 "Azure 승격을 진행할까?"; then echo RESULT=go; else echo RESULT=stop; fi')
        proc = self._popen(script, stdin)
        self.addCleanup(lambda: (proc.poll() is None and proc.kill(), proc.stdout.close()))
        return proc

    def _popen(self, script, stdin):
        return subprocess.Popen([drcheck.find_bash({}), "-c", script, "failover.sh", self.dir.replace("\\", "/"),
                                 LIB.replace("\\", "/")], stdin=stdin, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)

    def wait_pending(self):
        conf = {"approval_dir": os.path.join(self.dir, "approval")}
        for _ in range(50):
            p = approval.pending(conf)
            if p:
                return conf, p
            time.sleep(0.2)
        self.fail("pending.env가 생기지 않았다")

    def test_화면에서_승인하면_진행한다(self):
        proc = self.run_confirm(subprocess.PIPE)   # 입력은 열어 두고 아무것도 치지 않는다
        conf, p = self.wait_pending()
        self.assertEqual((p["step"], p["irreversible"], p["script"]), ("promote_azure", True, "failover.sh"))
        self.assertIsNotNone(approval.approve(conf, p["id"], "팀장"))
        proc.wait(timeout=20)   # 입력을 닫지 않고 기다린다(터미널이 열려 있는 상황)
        out = proc.stdout.read().decode("utf-8", "replace")
        proc.stdin.close()
        self.assertIn("RESULT=go", out)
        self.assertIn("LOG: 승인: promote_azure (화면, 팀장,", out)
        self.assertEqual(os.listdir(conf["approval_dir"]), [])   # 질문과 승인 파일을 치운다

    def test_터미널에서_yes를_치면_진행한다(self):
        proc = self.run_confirm(subprocess.PIPE)
        self.wait_pending()
        out = proc.communicate(b"yes\n", timeout=20)[0].decode("utf-8", "replace")
        self.assertIn("RESULT=go", out)
        self.assertIn("(터미널,", out)

    def test_yes가_아니면_멈춘다(self):
        proc = self.run_confirm(subprocess.PIPE)
        self.wait_pending()
        out = proc.communicate(b"n\n", timeout=20)[0].decode("utf-8", "replace")
        self.assertIn("RESULT=stop", out)

    def test_입력이_닫혀_있으면_멈춘다(self):
        proc = self.run_confirm(subprocess.DEVNULL)
        out = proc.communicate(timeout=20)[0].decode("utf-8", "replace")
        self.assertIn("RESULT=stop", out)


if __name__ == "__main__":
    unittest.main()
