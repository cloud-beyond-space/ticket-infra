import unittest

from drwatch import alerts, aws, drcheck, ops

TSV = "\n".join([
    "2026-12-29T03:00:00Z\tOK\t0.Route53 AWS\t정상 100%",
    "2026-12-29T03:00:01Z\tWARN\t0.heartbeat\t지표 없음",
    "2026-12-29T03:00:02Z\tOK\t0.결론\t훈련 시작 가능 [warm]",
    "이상한 줄",
    "2026-12-29T03:00:03Z\tFAIL\t1.Route53 AWS\t검사 지점 대부분 실패 (정상 0%)",
    "2026-12-29T03:00:03Z\tFAIL\t1.결론\t실제 사용자 장애\t탭이 든 설명",
])


def groups(**conclusions):
    return {num.lstrip("c"): {"conclusion": {"name": "결론", "status": s, "detail": ""}, "items": []}
            for num, s in conclusions.items()}


class DrCheck(unittest.TestCase):
    def test_tsv를_번호로_묶고_결론을_따로_뺀다(self):
        g = drcheck.group(drcheck.parse_tsv(TSV))
        self.assertEqual(sorted(g), ["0", "1"])
        self.assertEqual(g["0"]["conclusion"]["status"], "OK")
        self.assertEqual([i["name"] for i in g["0"]["items"]], ["Route53 AWS", "heartbeat"])
        self.assertEqual(g["1"]["conclusion"]["detail"], "실제 사용자 장애\t탭이 든 설명")

    def test_같은_항목이_두_번_나오면_뒤의_것(self):
        rows = drcheck.parse_tsv("t\tWARN\t1.Route53 AWS\t조회 실패\nt\tOK\t1.Route53 AWS\t정상 100%")
        self.assertEqual(drcheck.group(rows)["1"]["items"], [{"name": "Route53 AWS", "status": "OK", "detail": "정상 100%"}])

    def test_설정이_없으면_실행하지_않는다(self):
        with self.assertRaises(drcheck.CmdError):
            drcheck.run({}, drcheck.PRECHECK)


class Position(unittest.TestCase):
    """dr-status.sh의 판단 힌트와 같은 순서여야 한다."""

    def test_갈림(self):
        cases = [
            ({}, "none"),
            (groups(c1="OK"), "false_alarm"),
            (groups(c1="FAIL", c2="FAIL"), "rollback"),
            (groups(c1="FAIL", c2="OK", c3="WARN"), "fix_in_aws"),
            (groups(c1="FAIL", c2="OK", c3="FAIL", c5="FAIL"), "hold"),
            (groups(c1="FAIL", c2="OK", c3="FAIL", c5="OK", c6="FAIL"), "declare"),
            (groups(c1="FAIL", c2="OK", c3="FAIL", c5="OK", c6="WARN"), "wait"),
            (groups(c1="WARN", c2="OK", c3="FAIL", c5="OK", c6="WARN"), "wait"),
        ]
        for g, key in cases:
            self.assertEqual(ops.dr_position(g)["key"], key, g)


def src(data):
    return {"data": data, "error": None}


class Cards(unittest.TestCase):
    def test_못_읽은_값은_회색이고_숫자를_채우지_않는다(self):
        for c in ops.cards({}, {}):
            self.assertEqual((c["text"], c["color"], c["value"]), ("조회 안 됨", "gray", None), c["key"])
            self.assertTrue(c["why"], c["key"])
            self.assertTrue(c["basis"].startswith(("DR 판단", "모니터링 확인 순서")), c["key"])

    def test_로드밸런서_5xx는_비율과_건수를_같이_보여_주고_색을_칠하지_않는다(self):
        m = {"alb_req": {"value": 100, "points": [["t1", 100], ["t2", 100]]},
             "alb_target5xx": {"value": 6, "points": [["t2", 6]]}}
        c = ops.alb_errors(src(m))
        self.assertEqual((c["text"], c["color"], c["value"]), ("3.0% (6/200)", "plain", 3.0))
        self.assertIn("Target 5xx 6건", c["detail"])

    def test_요청이_0이면_0퍼센트(self):
        c = ops.alb_errors(src({"alb_req": {"value": 0, "points": [["t", 0]]}}))
        self.assertEqual(c["text"], "0.0% (0/0)")

    def test_AZ_하나가_죽으면_노랑_둘_다면_빨강(self):
        def detail(a, c):
            return src({"detail": {"pods": [], "nodes": [
                {"name": "n1", "ready": a, "zone": "ap-northeast-2a", "mode": ""},
                {"name": "n2", "ready": c, "zone": "ap-northeast-2c", "mode": ""}]}})
        self.assertEqual(ops.zones(detail(True, True))["color"], "green")
        self.assertEqual(ops.zones(detail(True, False))["color"], "yellow")
        self.assertEqual(ops.zones(detail(False, False))["color"], "red")
        self.assertEqual(ops.zones(detail(True, False))["text"], "a 1/1, c 0/1")

    def test_색은_모니터링팀_경보_상태를_따른다(self):
        alarms = [{"name": "rds-cpu", "state": "OK", "metrics": [["AWS/RDS", "CPUUtilization"]]},
                  {"name": "rds-conn", "state": "ALARM", "metrics": [["AWS/RDS", "DatabaseConnections"]]},
                  {"name": "rds-conn-2", "state": "OK", "metrics": [["AWS/RDS", "DatabaseConnections"]]}]
        index = ops.alarm_index(alarms)
        m = {"rds_cpu": {"value": 95, "points": []}, "rds_conn": {"value": 3, "points": []}}
        cpu, conn = ops.rds_load(src(m), index)
        self.assertEqual((cpu["color"], conn["color"]), ("green", "red"))  # 값이 아니라 경보 상태로 정한다
        self.assertIn("rds-conn", conn["detail"])
        plain_cpu, _ = ops.rds_load(src(m), {})
        self.assertEqual((plain_cpu["color"], plain_cpu["detail"]), ("plain", "걸린 경보 없음"))

    def test_평소에_AKS_backend가_0개면_EKS에서_AKS_실패는_예상된_것(self):
        m = src({"cross_fail": {"value": 5, "points": [["t", 5]]}})
        idle = src({"workloads": {"backend": {"desired": 0, "ready": 0}}})
        up = src({"workloads": {"backend": {"desired": 2, "ready": 2}}})
        index = ops.alarm_index([{"name": "cross", "state": "ALARM", "metrics": [["NS", "healthzFailures"]]}])
        expected = ops.cross_probe(m, idle, index, "NS")
        self.assertEqual((expected["text"], expected["color"], expected["expected"]), ("5회 (예상됨)", "plain", True))
        self.assertEqual(ops.cross_probe(m, up, index, "NS")["color"], "red")

    def test_AKS에서_본_AWS는_성공_실패_표본_없음을_구분한다(self):
        ok = ops.reverse_probe(src({"success": {"healthz": 1.0, "readyz": 1.0}, "code": {"healthz": 200.0, "readyz": 200.0}}))
        self.assertEqual((ok["text"], ok["color"]), ("정상", "green"))
        bad = ops.reverse_probe(src({"success": {"healthz": 1.0, "readyz": 0.0}, "code": {"healthz": 200.0, "readyz": 0.0}}))
        self.assertEqual((bad["text"], bad["color"]), ("실패", "red"))
        self.assertIn("readyz 실패 0", bad["detail"])
        self.assertEqual(ops.reverse_probe(src({"success": {}, "code": {}}))["text"], "표본 없음")
        self.assertIn("설정 없음", ops.reverse_probe(src(None))["detail"])

    def test_헬스_체크_세_개(self):
        c = ops.health_checks(src({"origin": 1.0, "switch": 1.0, "gate": 0.0}))
        self.assertEqual((c["color"], c["states"]["gate"]), ("yellow", "비정상"))
        self.assertEqual(ops.health_checks(src({"origin": 1.0, "switch": None}))["states"]["switch"], "표본 없음")
        self.assertIn("설정 없음", ops.health_checks(src({}))["detail"])

    def test_복제_지연과_heartbeat는_사전_점검_기준(self):
        lag, hb = ops.replication(src({"ReplicationLagSeconds": {"value": 2.0}, "HeartbeatAgeSeconds": {"value": 90.0}}))
        self.assertEqual((lag["text"], lag["color"], hb["color"]), ("2초", "green", "yellow"))

    def test_인증서는_만료만_빨강(self):
        self.assertEqual(ops.certificate(src(5))["color"], "plain")
        self.assertEqual(ops.certificate(src(0))["color"], "red")

    def test_의심_상태(self):
        self.assertFalse(ops.suspicious("bad", 1, [])["on"])
        self.assertTrue(ops.suspicious("bad", 2, [])["on"])
        self.assertTrue(ops.suspicious("ok", 0, [{"name": "a"}])["on"])
        self.assertFalse(ops.suspicious("unknown", 9, [])["on"])


class Pace(unittest.TestCase):
    def test_빠른_주기로_돌_이유(self):
        on, off = {"on": True, "reason": "x"}, {"on": False, "reason": ""}
        self.assertEqual(ops.fast_reason(off, None, False, None, False), "")
        self.assertEqual(ops.fast_reason(on, None, False, None, False), "장애 의심")
        self.assertEqual(ops.fast_reason(off, None, True, None, False), "전환·복귀 스크립트 실행 중")
        self.assertEqual(ops.fast_reason(off, None, False, {"id": "x"}, False), "승인 대기 중")
        self.assertEqual(ops.fast_reason(off, {"id": 1}, False, None, False), "회차 진행 중")
        self.assertEqual(ops.fast_reason(off, None, False, None, True), "판단 1~6번을 돌리는 중")
        self.assertEqual(ops.fast_reason(off, None, False, None, False, injected=True), "장애 주입 중")

    def test_출처의_주기는_빠를_때와_평소가_다르다(self):
        from drwatch.collector import Source
        fast = [False]
        src = Source("service", lambda: 1, 5, slow=15, fast=lambda: fast[0])
        self.assertEqual(src.pace(), 15)
        fast[0] = True
        self.assertEqual(src.pace(), 5)
        self.assertEqual(Source("opsmetrics", lambda: 1, 60).pace(), 60)   # slow가 없으면 늘 같은 주기


class Prometheus(unittest.TestCase):
    def test_즉시_조회_응답(self):
        from drwatch import azure
        data = {"status": "success", "data": {"result": [
            {"metric": {"check": "healthz"}, "value": [1798520000, "1"]},
            {"metric": {"check": "readyz"}, "value": [1798520000, "0"]}]}}
        self.assertEqual(azure.parse_prom(data), {"healthz": 1.0, "readyz": 0.0})
        with self.assertRaises(azure.CmdError):
            azure.parse_prom({"status": "error"})


class Metrics(unittest.TestCase):
    def test_차원_조건(self):
        lb = [{"Name": "LoadBalancer", "Value": "app/x/1"}]
        both = lb + [{"Name": "TargetGroup", "Value": "tg"}]
        self.assertTrue(aws.dims_match(lb, "only:LoadBalancer"))
        self.assertFalse(aws.dims_match(both, "only:LoadBalancer"))
        self.assertTrue(aws.dims_match([{"Name": "DBInstanceIdentifier", "Value": "db"}], "eq:DBInstanceIdentifier=db"))
        self.assertFalse(aws.dims_match([{"Name": "DBInstanceIdentifier", "Value": "other"}], "eq:DBInstanceIdentifier=db"))
        self.assertTrue(aws.dims_match(both, ""))

    def test_여러_줄_합치기(self):
        a, b = [["t1", 1], ["t2", 2]], [["t2", 5], ["t3", 1]]
        self.assertEqual(aws.merge_series([a, b], "Sum"), [["t1", 1], ["t2", 7], ["t3", 1]])
        self.assertEqual(aws.merge_series([a, b], "Average"), [["t1", 1], ["t2", 5], ["t3", 1]])


class Alarms(unittest.TestCase):
    def test_ALARM으로_바뀐_것만_새로_울린_것(self):
        def alarm(state):
            return [{"name": "region-down", "region": "us-east-1", "state": state}]
        fresh, states = alerts.newly_firing({}, alarm("OK"))
        self.assertEqual(fresh, [])
        fresh, states = alerts.newly_firing(states, alarm("ALARM"))
        self.assertEqual(len(fresh), 1)
        fresh, states = alerts.newly_firing(states, alarm("ALARM"))
        self.assertEqual(fresh, [])
        fresh, kept = alerts.newly_firing(states, None)   # 조회 실패는 상태를 지우지 않는다
        self.assertEqual((fresh, kept), ([], states))
        fresh, _ = alerts.newly_firing({}, alarm("ALARM"))  # 켜자마자 이미 울리고 있던 것
        self.assertEqual(len(fresh), 1)


if __name__ == "__main__":
    unittest.main()
