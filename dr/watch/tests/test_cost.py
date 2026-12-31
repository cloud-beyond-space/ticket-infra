import unittest

from drwatch import cost
from drwatch.store import Store

AWS = {"ResultsByTime": [
    {"TimePeriod": {"Start": "2026-12-01", "End": "2026-12-02"}, "Groups": [
        {"Keys": ["Amazon Relational Database Service"], "Metrics": {"UnblendedCost": {"Amount": "1.5", "Unit": "USD"}}},
        {"Keys": ["AmazonCloudWatch"], "Metrics": {"UnblendedCost": {"Amount": "0.25", "Unit": "USD"}}}]},
    {"TimePeriod": {"Start": "2026-12-02", "End": "2026-12-03"}, "Groups": [
        {"Keys": ["Amazon Relational Database Service"], "Metrics": {"UnblendedCost": {"Amount": "2", "Unit": "USD"}}}]}]}
AZURE = {"properties": {"columns": [{"name": "Cost"}, {"name": "UsageDate"}, {"name": "ResourceGroupName"},
                                    {"name": "ServiceName"}, {"name": "Currency"}],
                        "rows": [[100.0, 20261201, "OverTheUniverse-TicketService-dev-rg-core", "Azure Kubernetes Service", "KRW"],
                                 [50.0, 20261201, "mc_overtheuniverse-ticketservice-dev", "Azure Kubernetes Service", "KRW"],
                                 [999.0, 20261201, "kdt6-weact-rg", "Virtual Machines", "KRW"],
                                 [30.0, 20261202, "ticket-bootstrap-rg", "Storage", "KRW"]]}}


class Cost(unittest.TestCase):
    def test_AWS_응답을_줄로(self):
        rows = cost.parse_aws([AWS])
        self.assertEqual(len(rows), 3)
        self.assertEqual(rows[0], {"day": "2026-12-01", "service": "Amazon Relational Database Service",
                                   "amount": 1.5, "currency": "USD"})

    def test_Azure는_우리_리소스_그룹만_더한다(self):
        rows = cost.parse_azure(AZURE, ["overtheuniverse", "ticket"])
        self.assertEqual(rows, [
            {"day": "2026-12-01", "service": "Azure Kubernetes Service", "amount": 150.0, "currency": "KRW"},
            {"day": "2026-12-02", "service": "Storage", "amount": 30.0, "currency": "KRW"}])
        self.assertEqual(sum(r["amount"] for r in cost.parse_azure(AZURE, [])), 1179.0)  # 조건이 없으면 구독 전체

    def test_열이_다르면_틀린_값을_만들지_않는다(self):
        with self.assertRaises(ValueError):
            cost.parse_azure({"properties": {"columns": [{"name": "Cost"}], "rows": [[1]]}}, [])

    def test_저장하고_합계(self):
        store = Store(":memory:")
        store.replace_costs("aws", "2026-12-01", cost.parse_aws([AWS]))
        store.replace_costs("aws", "2026-12-01", cost.parse_aws([AWS]))  # 다시 받아도 두 배가 되지 않는다
        store.replace_costs("azure", "2026-12-01", cost.parse_azure(AZURE, ["ticket"]))
        s = cost.summarize(store.costs("2026-12-01"))
        self.assertEqual((s["aws"]["total"], s["aws"]["currency"]), (3.75, "USD"))
        self.assertEqual(s["aws"]["days"], [["2026-12-01", 1.75], ["2026-12-02", 2.0]])
        self.assertEqual(s["aws"]["services"][0], ["Amazon Relational Database Service", 3.5])
        self.assertEqual((s["azure"]["total"], s["azure"]["currency"]), (180.0, "KRW"))


class Overview(unittest.TestCase):
    def rows(self):
        out = []
        for d in range(1, 31):   # 11월: 하루 10
            out.append({"day": f"2026-11-{d:02d}", "cloud": "aws", "service": "EC2", "amount": 10.0, "currency": "USD"})
        for d in range(1, 11):   # 12월 1~10일: EC2 8, RDS 2. 9일만 EC2 40
            out.append({"day": f"2026-12-{d:02d}", "cloud": "aws", "service": "EC2", "amount": 40.0 if d == 9 else 8.0, "currency": "USD"})
            out.append({"day": f"2026-12-{d:02d}", "cloud": "aws", "service": "RDS", "amount": 2.0, "currency": "USD"})
            out.append({"day": f"2026-12-{d:02d}", "cloud": "azure", "service": "VPN Gateway", "amount": 3000.0, "currency": "KRW"})
        return out

    def test_누적_전월_대비_월말_예상_예산(self):
        groups = [{"day": "2026-12-01", "cloud": "azure", "grp": "rg-core", "amount": 3000.0, "currency": "KRW"}]
        v = cost.overview(self.rows(), groups, "2026-12-10", {"budget": {"aws": 400}, "usd_krw": 1400})
        aws = v["clouds"]["aws"]
        self.assertEqual(aws["total"], 132.0)             # 8*9 + 40 + 2*10
        self.assertEqual(aws["prev_same"], 100.0)         # 11월 1~10일
        self.assertEqual(aws["prev_total"], 300.0)
        self.assertIsNone(aws["forecast"])                # 공식 예측을 안 주면 월말 예상을 만들지 않는다
        self.assertEqual((aws["budget"], aws["budget_used"]), (400, 33.0))
        self.assertEqual(aws["top"], ["EC2", "RDS"])
        self.assertEqual(aws["days"][0], {"day": "2026-12-01", "parts": [8.0, 2.0], "rest": 0.0, "total": 10.0})
        self.assertEqual(aws["services"][0], {"name": "EC2", "amount": 112.0, "prev": 100.0})
        self.assertIsNone(aws["services"][1]["prev"])     # 지난달에 없던 서비스
        self.assertEqual(v["clouds"]["azure"]["groups"], [["rg-core", 3000.0]])
        self.assertIsNone(v["clouds"]["azure"]["budget_used"])   # 예산을 안 넣었으면 계산하지 않는다
        self.assertEqual(v["combined"]["total_krw"], 132 * 1400 + 30000)

    def test_월말_예상은_클라우드의_공식_예측만_쓴다(self):
        fc = {"aws": {"amount": 256.745, "source": "AWS Cost Explorer 비용 예측", "at": "2026-12-10T01:00:00Z", "month": "2026-12"},
              "azure": {"amount": 99999.0, "source": "x", "at": "2026-11-30T01:00:00Z", "month": "2026-11"}}
        v = cost.overview(self.rows(), [], "2026-12-10", {}, fc)
        self.assertEqual((v["clouds"]["aws"]["forecast"], v["clouds"]["aws"]["forecast_source"]), (256.75, "AWS Cost Explorer 비용 예측"))
        self.assertIsNone(v["clouds"]["azure"]["forecast"])   # 지난달에 받은 예측은 쓰지 않는다

    def test_예측을_못_받으면_이전_값을_지운다(self):
        store = Store(":memory:")
        store.set_setting("cost_forecast", {"aws": {"amount": 1.0, "month": "2026-12"}})
        def boom():
            raise RuntimeError("자료가 모자라다")
        cost.refresh({}, store, "2026-12-10T00:00:00Z", {"aws": lambda: []}, {"aws": boom})
        self.assertEqual(store.settings()["cost_forecast"], {})
        self.assertIn("자료가 모자라다", store.settings()["cost_status"]["aws"]["forecast_error"])
        cost.refresh({}, store, "2026-12-10T00:00:00Z", {"aws": lambda: []},
                     {"aws": lambda: {"amount": 5.0, "currency": "USD", "source": "s"}})
        self.assertEqual(store.settings()["cost_forecast"]["aws"]["month"], "2026-12")

    def test_지난달을_고르면_한_달_전체로_본다(self):
        v = cost.overview(self.rows(), [], "2026-12-10", {}, None, "2026-11")
        aws = v["clouds"]["aws"]
        self.assertEqual((v["month"], v["past"], v["last_day"]), ("2026-11", True, "2026-11-30"))
        self.assertEqual((aws["total"], len(aws["days"]), aws["prev_same"]), (300.0, 30, None))   # 10월 자료는 없다
        self.assertNotIn("azure", v["clouds"])                                                  # 11월에 Azure 비용이 없다
        self.assertEqual(cost.view_day("2026-12-10", "2026-12"), "2026-12-10")
        self.assertEqual(cost.view_day("2027-01-03", "2026-12"), "2027-01-01")

    def test_몇_달_전부터_받을지(self):
        from datetime import datetime, timezone
        now = datetime(2027, 1, 3, tzinfo=timezone.utc)
        self.assertEqual(cost.fetch_range(now, 3)[0], "2026-10-01")
        self.assertEqual(cost.azure_query(now, 3)["timePeriod"]["from"], "2026-10-01T00:00:00Z")

    def test_지난_달을_길게_받을_때는_클라우드마다_받은_범위만_바꾼다(self):
        store = Store(":memory:")
        old = [{"day": "2026-09-05", "service": "EC2", "amount": 1.0, "currency": "USD"}]
        store.replace_costs("aws", "2026-09-01", old)
        store.replace_costs("azure", "2026-09-01", [{"day": "2026-09-05", "service": "VM", "amount": 9.0, "currency": "KRW"}])
        new = [{"day": "2026-12-05", "service": "EC2", "amount": 2.0, "currency": "USD"}]
        def boom():
            raise RuntimeError("요청이 너무 많다")
        status = cost.refresh({}, store, "2026-12-10T00:00:00Z", {"aws": lambda: new, "azure": boom}, None, {"aws": 3, "azure": 3})
        self.assertEqual([r["day"] for r in store.costs("0000") if r["cloud"] == "aws"], ["2026-12-05"])   # 9월부터 새로 받은 것으로 바뀜
        self.assertEqual(len([r for r in store.costs("0000") if r["cloud"] == "azure"]), 1)                  # 실패한 쪽은 그대로
        self.assertIsNone(status["aws"]["error"])
        self.assertIn("요청이 너무 많다", status["azure"]["error"])

    def test_평소보다_많이_나온_날(self):
        aws = cost.overview(self.rows(), [], "2026-12-10", {})["clouds"]["aws"]
        self.assertEqual([s["day"] for s in aws["spikes"]], ["2026-12-09"])
        self.assertEqual((aws["spikes"][0]["total"], aws["spikes"][0]["avg"], aws["spikes"][0]["top"]), (42.0, 10.0, "EC2"))

    def test_환율이_없으면_합계를_만들지_않는다(self):
        self.assertIsNone(cost.overview(self.rows(), [], "2026-12-10", {})["combined"])

    def test_조회_범위는_지난달_1일부터(self):
        from datetime import datetime, timezone
        self.assertEqual(cost.fetch_range(datetime(2027, 1, 3, tzinfo=timezone.utc)), ("2026-12-01", "2027-01-04"))

    def test_리소스_그룹별(self):
        g = cost.parse_azure_groups(AZURE, ["overtheuniverse", "ticket"])
        self.assertEqual(sorted(x["grp"] for x in g), ["mc_overtheuniverse-ticketservice-dev",
                                                        "overtheuniverse-ticketservice-dev-rg-core", "ticket-bootstrap-rg"])


class RegionsMonthlySpikes(unittest.TestCase):
    PAGES = [{"ResultsByTime": [{"TimePeriod": {"Start": "2026-12-20"}, "Groups": [
        {"Keys": ["EC2", "ap-northeast-2"], "Metrics": {"UnblendedCost": {"Amount": "3", "Unit": "USD"}}},
        {"Keys": ["EC2", "us-east-1"], "Metrics": {"UnblendedCost": {"Amount": "1", "Unit": "USD"}}},
        {"Keys": ["Tax", "NoRegion"], "Metrics": {"UnblendedCost": {"Amount": "2", "Unit": "USD"}}}]}]}]

    def test_서비스와_리전으로_물은_응답을_서비스별과_리전별로(self):
        rows = cost.parse_aws(self.PAGES)
        self.assertEqual({r["service"]: r["amount"] for r in rows}, {"EC2": 4.0, "Tax": 2.0})   # 리전을 합친다
        regions = cost.parse_aws_regions(self.PAGES)
        self.assertEqual({r["region"]: r["amount"] for r in regions}, {"ap-northeast-2": 3.0, "us-east-1": 1.0, "global": 2.0})

    def test_Azure_리전별은_우리_리소스_그룹만(self):
        data = {"properties": {"columns": [{"name": n} for n in ("Cost", "UsageDate", "ResourceGroupName", "ResourceLocation", "Currency")],
                               "rows": [[100, 20261220, "rg-ticket", "Korea Central", "KRW"], [50, 20261220, "rg-ticket", "Unknown", "KRW"],
                                        [999, 20261220, "other-team", "Korea Central", "KRW"]]}}
        got = cost.parse_azure_regions(data, ["ticket"])
        self.assertEqual({r["region"]: r["amount"] for r in got}, {"koreacentral": 100.0, "global": 50.0})

    def test_화면에_그_달의_리전별_합계(self):
        rows = [{"day": "2026-12-20", "cloud": "aws", "service": "EC2", "amount": 4.0, "currency": "USD"}]
        regions = [{"day": "2026-12-20", "cloud": "aws", "region": "ap-northeast-2", "amount": 3.0, "currency": "USD"},
                   {"day": "2026-12-20", "cloud": "aws", "region": "us-east-1", "amount": 1.0, "currency": "USD"},
                   {"day": "2026-11-20", "cloud": "aws", "region": "us-east-1", "amount": 9.0, "currency": "USD"}]
        v = cost.overview(rows, None, "2026-12-29", {}, None, None, regions)
        self.assertEqual(v["clouds"]["aws"]["regions"], [["ap-northeast-2", 3.0], ["us-east-1", 1.0]])

    def test_월별_합계(self):
        rows = [{"day": "2026-11-20", "cloud": "aws", "service": "a", "amount": 10.0, "currency": "USD"},
                {"day": "2026-12-01", "cloud": "aws", "service": "a", "amount": 2.0, "currency": "USD"},
                {"day": "2026-12-02", "cloud": "azure", "service": "b", "amount": 3000.0, "currency": "KRW"}]
        self.assertEqual(cost.monthly(rows, {"usd_krw": 1000}), [
            {"month": "2026-11", "aws": 10.0, "azure": None, "aws_krw": 10000},
            {"month": "2026-12", "aws": 2.0, "azure": 3000, "aws_krw": 2000}])
        self.assertIsNone(cost.monthly(rows, {})[0]["aws_krw"])   # 환율이 없으면 환산하지 않는다

    def test_급증은_최근_것만_한_번씩_알린다(self):
        view = {"clouds": {"aws": {"currency": "USD", "spikes": [
            {"day": "2026-12-10", "total": 9.0, "avg": 3.0, "times": 3.0, "top": "EC2"},
            {"day": "2026-12-28", "total": 30.0, "avg": 10.0, "times": 3.0, "top": "RDS"}]}}}
        got = cost.new_spikes(view, "2026-12-29", set())
        self.assertEqual([g[0] for g in got], ["aws/2026-12-28"])          # 오래된 급증은 알리지 않는다
        self.assertIn("RDS", got[0][2])
        self.assertEqual(cost.new_spikes(view, "2026-12-29", {"aws/2026-12-28"}), [])

    def test_남은_자원_개수(self):
        raw = {"at": "t", "aws": {"kinds": [{"kind": "EBS 볼륨", "what": "", "items": ["a", "b"]}]},
               "azure": {"error": "x", "kinds": []}}
        self.assertEqual(cost.unused_view(raw)["count"], 2)
        self.assertIsNone(cost.unused_view(None))


if __name__ == "__main__":
    unittest.main()
