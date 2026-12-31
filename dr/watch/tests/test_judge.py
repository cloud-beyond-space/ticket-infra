import unittest

from drwatch import judge

AZ = ["20.41.107.87"]


def src(data=None, error=None):
    return {"data": data, "error": error}


def probe(ips, code=200, xcache="Miss from cloudfront", ctype="application/json"):
    return src({"ips": ips, "code": code, "ms": 80,
                "headers": {"X-Cache": xcache, "Content-Type": ctype}})


class ServiceTest(unittest.TestCase):
    def test_aws_normal(self):
        r = judge.service(probe(["18.244.60.1"]), AZ)
        self.assertEqual((r["status"], r["responder"], r["color"]), ("ok", "AWS", "green"))

    def test_maintenance_by_cloudfront_error(self):
        r = judge.service(probe(["18.244.60.1"], 503, "Error from cloudfront", "text/html"), AZ)
        self.assertEqual((r["status"], r["responder"], r["color"]), ("bad", "점검 페이지", "red"))

    def test_maintenance_served_with_200_html(self):
        r = judge.service(probe(["18.244.60.1"], 200, "Error from cloudfront", "text/html"), AZ)
        self.assertEqual((r["status"], r["responder"]), ("bad", "점검 페이지"))

    def test_azure_after_failover(self):
        r = judge.service(probe(AZ, 200, "", "application/json"), AZ)
        self.assertEqual((r["status"], r["responder"], r["color"]), ("ok", "Azure", "green"))

    def test_azure_not_ready(self):
        r = judge.service(probe(AZ, 502, "", "text/html"), AZ)
        self.assertEqual((r["status"], r["responder"]), ("bad", "Azure"))

    def test_no_response(self):
        r = judge.service(src({"ips": ["18.244.60.1"], "code": None, "http_error": "시간 초과"}), AZ)
        self.assertEqual((r["status"], r["responder"], r["color"]), ("bad", "응답 없음", "red"))

    def test_dns_failure_is_unknown_not_bad(self):
        r = judge.service(src({"ips": [], "dns_error": "조회 실패"}), AZ)
        self.assertEqual((r["status"], r["color"]), ("unknown", "gray"))

    def test_not_collected_yet(self):
        self.assertEqual(judge.service(None, AZ)["status"], "unknown")


class CellTest(unittest.TestCase):
    def test_failed_lookup_is_gray_never_zero(self):
        for fn in (judge.route53, judge.alb, judge.rds, judge.mysql, judge.appgw):
            c = fn(src(error="로그인 만료"))
            self.assertEqual((c["text"], c["color"]), ("조회 안 됨", "gray"))
            self.assertEqual(fn(None)["color"], "gray")

    def test_route53(self):
        self.assertEqual(judge.route53(src(["Success: 200"] * 5 + ["Failure"]))["text"], "정상")
        c = judge.route53(src(["Failure: timeout"] * 6))
        self.assertEqual((c["text"], c["color"]), ("비정상", "red"))

    def test_alb(self):
        self.assertEqual(judge.alb(src(["healthy"] * 4))["text"], "4/4")
        c = judge.alb(src(["unhealthy"] * 4))
        self.assertEqual((c["text"], c["color"]), ("0/4", "red"))
        self.assertEqual(judge.alb(src(["healthy", "draining"]))["color"], "yellow")

    def test_rds(self):
        self.assertEqual(judge.rds(src("available"))["text"], "살아 있음")
        self.assertEqual(judge.rds(src("stopped"))["color"], "red")

    def test_aws_pods_keep_target_when_scaled_to_zero(self):
        k = src({"workloads": {"backend": {"ready": 3, "desired": 3}, "frontend": {"ready": 3, "desired": 3}}})
        c, target = judge.pods(k, "aws", ["backend", "frontend"])
        self.assertEqual((c["text"], c["color"], target), ("6/6", "green", 6))
        k0 = src({"workloads": {"backend": {"ready": 0, "desired": 0}, "frontend": {"ready": 0, "desired": 0}}})
        c, target = judge.pods(k0, "aws", ["backend", "frontend"], target)
        self.assertEqual((c["text"], c["color"], target), ("0/6", "red", 6))

    def test_azure_pods_coming_up_are_yellow(self):
        k = src({"workloads": {"backend": {"ready": 0, "desired": 3}, "frontend": {"ready": 0, "desired": 3}}})
        c, _ = judge.pods(k, "azure", ["backend", "frontend"])
        self.assertEqual((c["text"], c["color"]), ("0/6", "yellow"))

    def test_aks_missing_is_gray_none(self):
        self.assertEqual(judge.aks_nodes(src(None), None)["text"], "없음")
        c, _ = judge.aks_pods(src(None), None, ["backend"])
        self.assertEqual((c["text"], c["color"]), ("없음", "gray"))

    def test_aks_creating_and_ready(self):
        arm = src({"count": 3, "provisioning": "Creating", "power": "Running"})
        self.assertEqual(judge.aks_nodes(arm, None)["color"], "yellow")
        k = src({"nodes": {"ready": 1, "total": 3}, "workloads": {}})
        ok = src({"count": 3, "provisioning": "Succeeded", "power": "Running"})
        c = judge.aks_nodes(ok, k)
        self.assertEqual((c["text"], c["color"]), ("1/3", "yellow"))

    def test_aks_pods_forbidden_is_unavailable(self):
        ok = src({"count": 2, "provisioning": "Succeeded", "power": "Running"})
        c, _ = judge.aks_pods(ok, src(error="권한 없음"), ["backend"])
        self.assertEqual((c["text"], c["color"]), ("조회 안 됨", "gray"))
        self.assertEqual(judge.aks_nodes(ok, src(error="권한 없음"))["text"], "2/2")

    def test_mysql(self):
        self.assertEqual(judge.mysql(src(None))["text"], "없음")
        self.assertEqual(judge.mysql(src("Creating"))["color"], "yellow")
        self.assertEqual(judge.mysql(src("Ready"), 1)["text"], "복제본")
        self.assertEqual(judge.mysql(src("Ready"), 0)["text"], "승격")
        self.assertEqual(judge.mysql(src("Ready"))["color"], "gray")

    def test_deleting_and_updating_are_not_called_creating(self):
        arm = src({"count": 2, "provisioning": "Deleting", "power": "Running"})
        self.assertEqual(judge.aks_nodes(arm, None)["text"], "삭제 중 (목표 2)")
        self.assertEqual(judge.mysql(src("Dropping"))["text"], "삭제 중")
        self.assertEqual(judge.mysql(src("Updating"))["text"], "변경 중")
        self.assertEqual(judge.mysql(src("Creating"))["text"], "생성 중")
        c = judge.mysql(src("Stopped"))
        self.assertEqual((c["text"], c["color"], c["detail"]), ("꺼짐", "gray", "Stopped"))
        self.assertEqual(judge.mysql(src("Failed"))["color"], "red")
        self.assertEqual(judge.mysql(src("Scaling"))["text"], "작업 중 (Scaling)")

    def test_appgw(self):
        self.assertEqual(judge.appgw(src({"state": "Running", "servers": ["Healthy", "Healthy"]}))["text"], "정상")
        c = judge.appgw(src({"state": "Running", "servers": ["Unhealthy", "Unhealthy"]}))
        self.assertEqual((c["text"], c["color"]), ("대기", "gray"))


if __name__ == "__main__":
    unittest.main()
