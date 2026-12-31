import unittest

from drwatch import runs, timeline


def snap(service_text, responder, **cells):
    return {"service": {"text": service_text, "responder": responder},
            "cells": {k: {"text": v} for k, v in cells.items()}}


class TimelineTest(unittest.TestCase):
    def test_diff_reports_only_changes(self):
        a = timeline.flatten(snap("정상", "AWS", eks_pods="6/6", rds="살아 있음"))
        b = timeline.flatten(snap("정상", "AWS", eks_pods="0/6", rds="살아 있음"))
        ev = timeline.diff(a, b, "2026-12-18T14:02:10Z")
        self.assertEqual(len(ev), 1)
        self.assertEqual((ev[0]["label"], ev[0]["old"], ev[0]["new"]), ("AWS 앱 파드", "6/6", "0/6"))

    def test_first_snapshot_makes_no_events(self):
        self.assertEqual(timeline.diff({}, {"rds": "살아 있음"}, "t"), [])

    def test_debounce_needs_two_in_a_row(self):
        d = timeline.Debouncer()
        self.assertEqual(d.settle({"service": "정상 (AWS)"})["service"], "정상 (AWS)")
        self.assertEqual(d.settle({"service": "비정상 (응답 없음)"})["service"], "정상 (AWS)")
        self.assertEqual(d.settle({"service": "정상 (AWS)"})["service"], "정상 (AWS)")
        d.settle({"service": "비정상 (점검 페이지)"})
        self.assertEqual(d.settle({"service": "비정상 (점검 페이지)"})["service"], "비정상 (점검 페이지)")

    def test_debounce_leaves_other_keys_alone(self):
        d = timeline.Debouncer()
        d.settle({"service": "a", "eks_pods": "6/6"})
        self.assertEqual(d.settle({"service": "a", "eks_pods": "0/6"})["eks_pods"], "0/6")


def run(strategy, t0, t2, t6, fb=None, rpo=None, ended=True):
    phases = {"T0": {"ts": t0}, "T2": {"ts": t2}, "T6": {"ts": t6}}
    if fb:
        phases["FB_START"], phases["FB_END"] = {"ts": fb[0]}, {"ts": fb[1]}
    return {"strategy": strategy, "phases": phases, "rpo": rpo, "ended": "x" if ended else None}


class RunsTest(unittest.TestCase):
    def test_compute(self):
        r = run("웜", "2026-12-18T14:00:00Z", "2026-12-18T14:05:00Z", "2026-12-18T14:12:30Z",
                ("2026-12-18T15:00:00Z", "2026-12-18T15:20:00Z"))
        self.assertEqual(runs.compute(r), {"rto_total": 750, "rto_tech": 450, "failback": 1200})

    def test_missing_phase_gives_none(self):
        self.assertEqual(runs.compute({"phases": {"T0": {"ts": "2026-12-18T14:00:00Z"}}})["rto_total"], None)

    def test_summary_median_skips_unfinished_and_yaksik(self):
        base = "2026-12-18T14:00:00Z"
        rs = [run("웜", base, base, "2026-12-18T14:10:00Z", rpo=2),
              run("웜", base, base, "2026-12-18T14:20:00Z", rpo=4),
              run("웜", base, base, "2026-12-18T14:12:00Z", rpo=9),
              run("웜", base, base, "2026-12-18T15:00:00Z", ended=False),
              run("약식", base, base, "2026-12-18T14:01:00Z")]
        s = runs.summarize(rs)
        self.assertEqual((s["웜"]["count"], s["웜"]["rto_total"], s["웜"]["rpo"]), (3, 720, 4))
        self.assertEqual(s["파일럿"], {"count": 0, "rto_total": None, "rto_tech": None, "failback": None, "rpo": None})
        self.assertNotIn("약식", s)

    def test_phase_from_metric(self):
        self.assertEqual(runs.phase_from_metric(5.0), "T5")
        self.assertIsNone(runs.phase_from_metric(None))
        self.assertIsNone(runs.phase_from_metric(9))


class PhasesFromPoints(unittest.TestCase):
    def test_first_time_of_each_new_phase_after_run_start(self):
        points = [["2026-12-20T04:59:50Z", 6], ["2026-12-20T05:00:10Z", 0], ["2026-12-20T05:03:02Z", 2],
                  ["2026-12-20T05:05:40Z", 4], ["2026-12-20T05:05:41Z", 4], ["2026-12-20T05:05:55Z", 3]]
        found = runs.phases_from_points(points, "2026-12-20T05:00:00Z", {"T0": {"ts": "x", "source": "수동"}})
        self.assertEqual(found, [("T2", "2026-12-20T05:03:02Z"), ("T4", "2026-12-20T05:05:40Z"),
                                 ("T3", "2026-12-20T05:05:55Z")])

    def test_cli_time_is_rewritten_to_z_form(self):
        from drwatch import aws
        self.assertEqual(aws._utc("2026-12-20T14:00:07+09:00"), "2026-12-20T05:00:07Z")


if __name__ == "__main__":
    unittest.main()
