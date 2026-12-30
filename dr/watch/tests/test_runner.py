import os
import shutil
import tempfile
import time
import unittest

from drwatch import approval, drcheck, runner
from drwatch.store import Store

LIB = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))),
                   "infra-repo", "dr", "approval-lib.sh")
# 클라우드를 건드리지 않는 가짜 전환 스크립트. 승인 질문 두 개만 실제 함수(confirm)를 쓴다
FAKE = '''#!/usr/bin/env bash
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; LOG_DIR="$ROOT/dr/dr-logs"; STRATEGY=warm
log() { echo "LOG: $*"; }
. "$ROOT/dr/approval-lib.sh"
echo "1. 선언 기록 FROM_STEP=${FROM_STEP:-없음}"
confirm declare 0 "DR 선언됨. 계속할까?" || { echo "중단했다"; exit 1; }
echo "5. 복제 중지"
confirm promote_azure 1 "Azure 승격을 진행할까?" || { echo "중단했다. 복제만 끊긴 상태다"; exit 1; }
echo "6. Azure DB 승격"
'''


def snap(position="declare", mysql="복제본"):
    return {"drcheck": {"position": {"key": position, "text": "판단 글"}}, "cells": {"mysql": {"text": mysql}}}


class Gate(unittest.TestCase):
    def g(self, kind="failover", snapshot=None, user="팀장", login=True, running=False, configured=True):
        return runner.gate(kind, snapshot if snapshot is not None else snap(), user, login, running, configured)

    def test_로그인한_계정만_실행한다(self):
        for g in (self.g(user=None), self.g(login=False)):   # 로그인 안 함, 계정이 아예 없음
            self.assertEqual((g["ok"], g["forceable"]), (False, False))
            self.assertIn("로그인", g["why"])

    def test_사유를_적어도_못_푸는_잠금(self):
        self.assertFalse(self.g(running=True)["forceable"])
        self.assertFalse(self.g(configured=False)["forceable"])
        self.assertFalse(self.g(kind="rm -rf")["ok"])

    def test_전환은_판단이_DR_선언일_때만_열린다(self):
        self.assertTrue(self.g(snapshot=snap("declare"))["ok"])
        for key in ("none", "false_alarm", "rollback", "fix_in_aws", "hold", "wait"):
            g = self.g(snapshot=snap(key))
            self.assertEqual((g["ok"], g["forceable"]), (False, True), key)

    def test_복귀는_Azure가_승격_상태일_때만_열린다(self):
        self.assertTrue(self.g("failback", snap(mysql="승격"))["ok"])
        g = self.g("failback", snap(mysql="복제본"))
        self.assertEqual((g["ok"], g["forceable"]), (False, True))


class InjectGate(unittest.TestCase):
    """장애를 만드는 버튼이다. 훈련 회차가 진행 중일 때만 열리고, 사유를 적어도 풀 수 없다."""

    def g(self, kind="inject", count=0, user="팀장", active={"strategy": "웜", "n": 5}, running=False):
        snapshot = {"inject": {"count": count, "total": 7}}
        return runner.gate(kind, snapshot, user, True, running, True, active)

    def test_회차가_진행_중일_때만_열린다(self):
        self.assertTrue(self.g()["ok"])
        closed = self.g(active=None)
        self.assertEqual((closed["ok"], closed["forceable"]), (False, False))
        self.assertIn("회차", closed["why"])

    def test_로그인_없이는_안_되고_실행_중에도_안_된다(self):
        self.assertFalse(self.g(user=None)["ok"])
        self.assertFalse(self.g(running=True)["ok"])

    def test_이미_주입돼_있으면_다시_주입하지_않는다(self):
        self.assertFalse(self.g(count=7)["ok"])
        self.assertTrue(self.g(count=None)["ok"])     # 상태를 못 읽어도 막지는 않는다(스크립트가 스스로 확인한다)

    def test_해제는_회차가_없어도_된다(self):
        self.assertTrue(self.g("release", count=7, active=None)["ok"])
        self.assertFalse(self.g("release", count=7, active=None, user=None)["ok"])

    def test_NACL_ID는_설정이나_DR_스크립트_설정_파일에서(self):
        self.assertEqual(runner.nacl_id({"nacl_id": "acl-1"}), "acl-1")
        self.assertIsNone(runner.nacl_id({}))
        d = tempfile.mkdtemp()
        os.makedirs(os.path.join(d, "dr", "check"))
        with open(os.path.join(d, "dr", "check", "dr-check.env"), "w", encoding="utf-8") as f:
            f.write('STRATEGY=warm\nNACL_ID="acl-0abc"   # 기본 NACL\n')
        self.assertEqual(runner.nacl_id({"repo_dir": d}), "acl-0abc")

    def test_주입_규칙_수(self):
        from drwatch import aws
        entries = [{"Egress": False, "RuleNumber": n} for n in (80, 81, 90, 100, 32767)] + [{"Egress": True, "RuleNumber": 90}]
        self.assertEqual(aws.count_inject(entries), 3)


@unittest.skipUnless(os.path.isfile(LIB) and drcheck.find_bash({}), "approval-lib.sh 또는 bash가 없다")
class Run(unittest.TestCase):
    def setUp(self):
        self.repo = tempfile.mkdtemp()
        os.makedirs(os.path.join(self.repo, "dr"))
        shutil.copy(LIB, os.path.join(self.repo, "dr", "approval-lib.sh"))
        with open(os.path.join(self.repo, "dr", "failover.sh"), "w", encoding="utf-8", newline="\n") as f:
            f.write(FAKE)
        self.conf = {"repo_dir": self.repo}
        self.store = Store(":memory:")
        self.r = runner.Runner(self.conf, self.store)
        self.addCleanup(lambda: self.r.proc and self.r.proc.poll() is None and self.r.proc.kill())

    def wait(self, check, what):
        for _ in range(100):
            value = check()
            if value:
                return value
            time.sleep(0.2)
        self.fail(f"{what}: 기다려도 안 됐다. 출력: {[l['text'] for l in self.r.lines]}")

    def test_NACL이_나뉘어_있으면_두_곳의_주입_규칙을_더한다(self):
        def rules(*numbers):
            return {"Entries": [{"Egress": False, "RuleNumber": n} for n in numbers]}
        self.assertEqual(aws.inject_count([rules(80, 81, 82, 83, 90, 91, 100), rules(92, 110)]), 7)
        self.assertEqual(aws.inject_count([rules(80, 81, 82, 83, 90, 91, 92, 100)]), 7)
        self.assertEqual(aws.inject_count([]), 0)

    def test_시작하고_화면_승인으로_진행하고_멈춘다(self):
        launch = self.r.start("failover", "팀장", forced=True, reason="단위 시험", from_step=None)
        self.assertTrue(self.r.running())
        with self.assertRaises(RuntimeError):      # 한 번에 하나만
            self.r.start("failover", "팀장")
        first = self.wait(lambda: approval.pending(self.conf), "첫 승인 질문")
        self.assertEqual(first["step"], "declare")
        approval.approve(self.conf, first["id"], "팀장")
        second = self.wait(lambda: (p := approval.pending(self.conf)) and p["step"] == "promote_azure" and p, "둘째 승인 질문")
        self.assertTrue(second["irreversible"])
        self.assertTrue(self.r.decline())           # 되돌릴 수 없는 질문에서 승인하지 않고 멈춘다
        self.wait(lambda: not self.r.running() and self.r.job["ended_at"], "스크립트 종료")
        text = "\\n".join(l["text"] for l in self.r.lines)
        self.assertIn("1. 선언 기록 FROM_STEP=없음", text)
        self.assertIn("LOG: 승인: declare (화면, 팀장,", text)
        self.assertIn("5. 복제 중지", text)
        self.assertIn("중단했다. 복제만 끊긴 상태다", text)
        self.assertNotIn("6. Azure DB 승격", text)   # 승격까지 가지 않았다
        row = self.store.launches()[0]
        self.assertEqual((row["id"], row["kind"], row["started_by"], row["forced"], row["reason"], row["exit_code"]),
                         (launch, "failover", "팀장", 1, "단위 시험", 1))
        with open(row["log_path"], encoding="utf-8") as f:
            self.assertIn("5. 복제 중지", f.read())
        self.assertFalse(self.r.decline())           # 끝난 뒤에는 보낼 곳이 없다

    def test_이어서_할_단계를_넘긴다(self):
        self.r.start("failover", "팀장", from_step="7")
        self.wait(lambda: any("FROM_STEP=7" in l["text"] for l in self.r.lines), "FROM_STEP 전달")
        self.r.decline()
        self.wait(lambda: not self.r.running(), "스크립트 종료")

    def test_장애_주입은_질문을_건너뛰고_인자와_NACL을_넘긴다(self):
        with open(os.path.join(self.repo, "dr", "inject.sh"), "w", encoding="utf-8", newline="\n") as f:
            f.write('echo "인자=$1 YES=${YES:-} NACL=${NACL_ID:-}"\necho "T0 주입 완료 ($NACL_ID)"\n')
        seen = []
        r = runner.Runner({"repo_dir": self.repo, "nacl_id": "acl-test"}, self.store, on_line=lambda job, text, ts: seen.append((job["kind"], text)))
        r.start("inject", "팀장")
        self.r = r
        self.wait(lambda: not r.running() and r.job["ended_at"], "주입 스크립트 종료")
        text = "\n".join(l["text"] for l in r.lines)
        self.assertIn("인자=apply YES=1 NACL=acl-test", text)
        self.assertIn(("inject", "T0 주입 완료 (acl-test)"), seen)
        self.assertEqual(r.job["exit_code"], 0)
        r.start("release", "팀장")
        self.wait(lambda: not r.running() and r.job["ended_at"], "해제 스크립트 종료")
        self.assertIn("인자=release YES=1", "\n".join(l["text"] for l in r.lines))

    def test_스크립트가_없으면_시작하지_않는다(self):
        with self.assertRaises(RuntimeError):
            self.r.start("failback", "팀장")


if __name__ == "__main__":
    unittest.main()
