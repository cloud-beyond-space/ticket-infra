"""비용 조회. AWS Cost Explorer와 Azure Cost Management를 직접 읽는다(이번 달, 일별, 서비스별).

AWS는 조회 한 번에 0.01달러가 든다. 그래서 몇 시간에 한 번과 화면의 "지금 갱신"으로만 부르고, 결과는 SQLite에 둔다.
Azure 구독은 다른 팀과 같이 쓴다. 우리 리소스 그룹만 골라 더한다.
"""
import json
import os
import tempfile
from datetime import datetime, timedelta, timezone

from .cli import run, run_json


def month_range(now=None):
    now = now or datetime.now(timezone.utc)
    return now.strftime("%Y-%m-01"), (now + timedelta(days=1)).strftime("%Y-%m-%d")


def fetch_range(now=None, months_back=1):
    """조회 범위: months_back 달 전의 1일부터 내일까지. 기본은 지난달 1일부터(전월 대비용)."""
    now = now or datetime.now(timezone.utc)
    first = now.replace(day=1)
    for _ in range(months_back):
        first = (first - timedelta(days=1)).replace(day=1)
    return first.strftime("%Y-%m-%d"), (now + timedelta(days=1)).strftime("%Y-%m-%d")


def parse_aws(pages):
    """서비스별 줄. 서비스와 리전 두 가지로 물은 응답이면 리전을 합쳐 서비스별로 만든다."""
    total = {}
    for data in pages:
        for r in data.get("ResultsByTime", []):
            for g in r.get("Groups", []):
                m = g["Metrics"]["UnblendedCost"]
                key = (r["TimePeriod"]["Start"], g["Keys"][0], m["Unit"])
                total[key] = total.get(key, 0.0) + float(m["Amount"])
    return [{"day": d, "service": s, "amount": a, "currency": c} for (d, s, c), a in total.items()]


def parse_aws_regions(pages):
    """리전별 일별 합계. 리전이 없는 비용(전역 서비스, 세금)은 "global"로 모은다."""
    total = {}
    for data in pages:
        for r in data.get("ResultsByTime", []):
            for g in r.get("Groups", []):
                if len(g["Keys"]) < 2:
                    continue
                m = g["Metrics"]["UnblendedCost"]
                region = g["Keys"][1] if g["Keys"][1] and g["Keys"][1] != "NoRegion" else "global"
                key = (r["TimePeriod"]["Start"], region, m["Unit"])
                total[key] = total.get(key, 0.0) + float(m["Amount"])
    return [{"day": d, "region": reg, "amount": a, "currency": c} for (d, reg, c), a in sorted(total.items())]


def parse_azure_regions(data, needles):
    """리전별 일별 합계(우리 리소스 그룹만). 리소스 그룹과 위치로 물은 응답을 읽는다."""
    props = data.get("properties") or {}
    cols = [c["name"] for c in props.get("columns", [])]
    names = ("Cost", "UsageDate", "ResourceGroupName", "ResourceLocation", "Currency")
    if not all(n in cols for n in names):
        raise ValueError("Azure 비용 응답의 열이 예상과 다르다")
    i = {n: cols.index(n) for n in names}
    total = {}
    for r in props.get("rows", []):
        if not ours(r[i["ResourceGroupName"]], needles):
            continue
        d = str(r[i["UsageDate"]])
        region = (r[i["ResourceLocation"]] or "global").lower().replace(" ", "")
        key = (f"{d[:4]}-{d[4:6]}-{d[6:8]}", "global" if region in ("unknown", "unassigned") else region, r[i["Currency"]])
        total[key] = total.get(key, 0.0) + float(r[i["Cost"]])
    return [{"day": day, "region": reg, "amount": amount, "currency": cur} for (day, reg, cur), amount in sorted(total.items())]


def azure_region_query(now=None, months_back=1):
    q = azure_query(now, months_back)
    q["dataset"] = {**q["dataset"], "grouping": [{"type": "Dimension", "name": "ResourceGroupName"},
                                                 {"type": "Dimension", "name": "ResourceLocation"}]}
    return q


def fetch_aws(cfg, months_back=1):
    start, end = fetch_range(months_back=months_back)
    base = ["aws", "--profile", cfg["profile"], "--region", "us-east-1", "--output", "json", "ce", "get-cost-and-usage",
            "--time-period", f"Start={start},End={end}", "--granularity", "DAILY", "--metrics", "UnblendedCost",
            "--group-by", "Type=DIMENSION,Key=SERVICE"]
    pages, token = [], None
    for _ in range(10):  # 쪽마다 요금이 붙는다. 두 달 치는 보통 한두 쪽이다
        data = run_json(base + (["--next-page-token", token] if token else []), timeout=40)
        pages.append(data)
        token = data.get("NextPageToken")
        if not token:
            break
    return parse_aws(pages)


def ours(group, needles):
    """우리 리소스 그룹인지. 조건이 비어 있으면 구독 전체를 본다."""
    name = (group or "").lower()
    return not needles or any(n.lower() in name for n in needles)


def parse_azure(data, needles):
    props = data.get("properties") or {}
    cols = [c["name"] for c in props.get("columns", [])]
    idx = {name: cols.index(name) for name in ("Cost", "UsageDate", "ResourceGroupName", "ServiceName", "Currency")
           if name in cols}
    if len(idx) < 5:
        raise ValueError("Azure 비용 응답의 열이 예상과 다르다")
    total = {}
    for r in props.get("rows", []):
        if not ours(r[idx["ResourceGroupName"]], needles):
            continue
        d = str(r[idx["UsageDate"]])
        key = (f"{d[:4]}-{d[4:6]}-{d[6:8]}", r[idx["ServiceName"]] or "기타", r[idx["Currency"]])
        total[key] = total.get(key, 0.0) + float(r[idx["Cost"]])
    return [{"day": day, "service": service, "amount": amount, "currency": currency}
            for (day, service, currency), amount in sorted(total.items())]


def parse_azure_groups(data, needles):
    """리소스 그룹별 일별 합계(우리 것만)."""
    props = data.get("properties") or {}
    cols = [c["name"] for c in props.get("columns", [])]
    if not all(n in cols for n in ("Cost", "UsageDate", "ResourceGroupName", "Currency")):
        raise ValueError("Azure 비용 응답의 열이 예상과 다르다")
    i = {n: cols.index(n) for n in ("Cost", "UsageDate", "ResourceGroupName", "Currency")}
    total = {}
    for r in props.get("rows", []):
        if not ours(r[i["ResourceGroupName"]], needles):
            continue
        d = str(r[i["UsageDate"]])
        key = (f"{d[:4]}-{d[4:6]}-{d[6:8]}", (r[i["ResourceGroupName"]] or "기타").lower(), r[i["Currency"]])
        total[key] = total.get(key, 0.0) + float(r[i["Cost"]])
    return [{"day": day, "grp": grp, "amount": amount, "currency": cur} for (day, grp, cur), amount in sorted(total.items())]


def azure_query(now=None, months_back=1):
    """일별, 리소스 그룹·서비스별로 묻는 본문."""
    start, end = fetch_range(now, months_back)
    return {"type": "ActualCost", "timeframe": "Custom", "timePeriod": {"from": start + "T00:00:00Z", "to": end + "T00:00:00Z"},
            "dataset": QUERY["dataset"]}


QUERY = {"type": "ActualCost", "timeframe": "MonthToDate", "dataset": {
    "granularity": "Daily", "aggregation": {"totalCost": {"name": "Cost", "function": "Sum"}},
    "grouping": [{"type": "Dimension", "name": "ResourceGroupName"}, {"type": "Dimension", "name": "ServiceName"}]}}


def fetch_azure(conf, months_back=1):
    sub = run(["az", "account", "show", "--query", "id", "-o", "tsv"], timeout=40).strip()
    fd, path = tempfile.mkstemp(prefix="drwatch-cost-", suffix=".json")  # 따옴표가 든 본문은 파일로 넘긴다
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(azure_query(months_back=months_back), f)
    try:
        data = run_json(["az", "rest", "--method", "post", "--url",
                         f"https://management.azure.com/subscriptions/{sub}/providers/Microsoft.CostManagement/query"
                         "?api-version=2023-11-01", "--body", "@" + path, "-o", "json"], timeout=60)
    finally:
        os.remove(path)
    needles = conf.get("azure_resource_groups_contain") or []
    return {"rows": parse_azure(data, needles), "groups": parse_azure_groups(data, needles)}


def refresh(cfg, store, now_iso, fetchers=None, forecasters=None, months_back=1):
    """두 클라우드를 따로 조회해 저장한다. 한쪽이 실패해도 다른 쪽은 저장하고, 실패 이유는 상태에 남긴다.

    fetchers: {"aws": 함수, "azure": 함수}. 없으면 명령 방식으로 조회한다.
    """
    status = store.settings().get("cost_status", {})
    back = months_back if isinstance(months_back, dict) else {"aws": months_back, "azure": months_back}
    fetchers = fetchers or {"aws": lambda: fetch_aws(cfg["aws"], back.get("aws", 1)),
                            "azure": lambda: fetch_azure(cfg["cost"], back.get("azure", 1))}
    for cloud, fn in fetchers.items():
        try:
            got = fn()
            rows, groups = (got["rows"], got.get("groups")) if isinstance(got, dict) else (got, None)
            since = fetch_range(months_back=back.get(cloud, 1))[0]   # 받은 범위만 새 값으로 바꾼다
            store.replace_costs(cloud, since, rows)
            if groups is not None:
                store.replace_cost_groups(cloud, since, groups)
            if isinstance(got, dict) and got.get("regions") is not None:
                store.replace_cost_regions(cloud, since, got["regions"])
            status[cloud] = {"at": now_iso, "error": None}
        except Exception as e:
            prev = status.get(cloud) or {}
            status[cloud] = {"at": prev.get("at"), "error": str(e)[:200] or type(e).__name__, "tried": now_iso}
    store.set_setting("cost_status", status)
    # 공식 예측. 실패하거나 방식이 지원하지 않으면 이전 값을 지워서 화면에 낡은 예상이 남지 않게 한다
    forecast = {}
    for cloud, fn in (forecasters or {}).items():
        try:
            got = fn()
            if got and got.get("amount") is not None:
                forecast[cloud] = {**got, "at": now_iso, "month": now_iso[:7]}
        except Exception as e:
            status.setdefault(cloud, {})["forecast_error"] = str(e)[:200] or type(e).__name__
    store.set_setting("cost_forecast", forecast)
    store.set_setting("cost_status", status)
    return status


def summarize(rows):
    """화면용: 클라우드마다 통화, 합계, 일별 합계, 서비스별 합계(큰 것부터)."""
    out = {}
    for r in rows:
        c = out.setdefault(r["cloud"], {"currency": r["currency"], "total": 0.0, "days": {}, "services": {}})
        c["total"] += r["amount"]
        c["days"][r["day"]] = c["days"].get(r["day"], 0.0) + r["amount"]
        c["services"][r["service"]] = c["services"].get(r["service"], 0.0) + r["amount"]
    for c in out.values():
        c["total"] = round(c["total"], 2)
        c["days"] = [[d, round(v, 2)] for d, v in sorted(c["days"].items())]
        c["services"] = [[s, round(v, 2)] for s, v in sorted(c["services"].items(), key=lambda x: -x[1]) if round(v, 2)]
    return out


TOP = 5  # 일별 그림에 따로 그리는 서비스 수. 나머지는 "그 밖"으로 묶는다


def view_day(today, month=None):
    """지난달을 볼 때는 그 달이 다 끝난 것으로 본다: 그다음 달 1일을 '오늘'로 쓴다."""
    if not month or month == today[:7]:
        return today
    y, m = int(month[:4]), int(month[5:7])
    return f"{y + (m == 12)}-{m % 12 + 1:02d}-01"


def overview(rows, groups, today, conf, forecasts=None, month=None, regions=None):
    """비용 첫 화면에 필요한 값. rows: store.costs(), today: "YYYY-MM-DD"(UTC), conf: 설정의 cost.

    forecasts: 클라우드가 내준 공식 예측({"aws": {"amount", "source", "at"}, ...}). 없으면 월말 예상을 만들지 않는다.
    돌려주는 값은 클라우드마다: 이번 달 누적, 전월 같은 기간, 전월 전체, 월말 예상(공식 예측), 예산,
    일별(상위 서비스 + 그 밖), 서비스 표(전월 같은 기간 대비), 평소보다 많이 나온 날, 리소스 그룹별.
    """
    past = bool(month) and month != today[:7]
    today = view_day(today, month)
    month = month or today[:7]
    prev_month = (datetime.strptime(month + "-01", "%Y-%m-%d") - timedelta(days=1)).strftime("%Y-%m")
    dom = 31 if past else int(today[8:10])   # 지난달은 한 달 전체끼리 비교한다
    ratio = float(conf.get("spike_ratio", 1.5))
    budgets = conf.get("budget") or {}
    out = {}
    for cloud in sorted({r["cloud"] for r in rows}):
        mine = [r for r in rows if r["cloud"] == cloud]
        cur = [r for r in mine if r["day"][:7] == month]
        if not cur:   # 그 달에 이 클라우드 비용이 없으면 칸을 만들지 않는다
            continue
        prev = [r for r in mine if r["day"][:7] == prev_month]
        prev_same = [r for r in prev if int(r["day"][8:10]) <= dom]
        total = sum(r["amount"] for r in cur)
        by_day, by_service, prev_service = {}, {}, {}
        for r in cur:
            by_day.setdefault(r["day"], {})
            by_day[r["day"]][r["service"]] = by_day[r["day"]].get(r["service"], 0.0) + r["amount"]
            by_service[r["service"]] = by_service.get(r["service"], 0.0) + r["amount"]
        for r in prev_same:
            prev_service[r["service"]] = prev_service.get(r["service"], 0.0) + r["amount"]
        top = [s for s, _ in sorted(by_service.items(), key=lambda x: -x[1])[:TOP]]
        days = []
        for day in sorted(by_day):
            parts = [round(by_day[day].get(s, 0.0), 2) for s in top]
            rest = round(sum(v for s, v in by_day[day].items() if s not in top), 2)
            days.append({"day": day, "parts": parts, "rest": rest, "total": round(sum(by_day[day].values()), 2)})
        # 월말 예상은 직접 계산하지 않는다. 클라우드의 공식 예측(이번 달 것)만 쓴다
        fc = (forecasts or {}).get(cloud) or {}
        forecast = round(fc["amount"], 2) if fc.get("amount") is not None and fc.get("month") == month else None
        spikes = []
        totals = [d["total"] for d in days]
        for i, d in enumerate(days):
            before = totals[max(0, i - 7):i]
            if len(before) >= 3:
                avg = sum(before) / len(before)
                if avg > 0 and d["total"] > avg * ratio and d["day"] < today:
                    spikes.append({"day": d["day"], "total": d["total"], "avg": round(avg, 2),
                                   "times": round(d["total"] / avg, 1),
                                   "top": max(by_day[d["day"]].items(), key=lambda x: x[1])[0]})
        budget = budgets.get(cloud)
        grp = {}
        for g in groups or []:
            if g["cloud"] == cloud and g["day"][:7] == month:
                grp[g["grp"]] = grp.get(g["grp"], 0.0) + g["amount"]
        out[cloud] = {
            "currency": mine[0]["currency"], "total": round(total, 2),
            "prev_same": round(sum(r["amount"] for r in prev_same), 2) if prev else None,
            "prev_total": round(sum(r["amount"] for r in prev), 2) if prev else None,
            "forecast": forecast, "forecast_source": fc.get("source") if forecast is not None else None,
            "forecast_at": fc.get("at") if forecast is not None else None, "budget": budget,
            "budget_used": round(total * 100 / budget, 1) if budget else None,
            "top": top, "days": days, "spikes": spikes[-5:],
            "services": [{"name": s, "amount": round(v, 2), "prev": round(prev_service[s], 2) if s in prev_service else None}
                         for s, v in sorted(by_service.items(), key=lambda x: -x[1]) if round(v, 2)],
            "groups": [[g, round(v, 2)] for g, v in sorted(grp.items(), key=lambda x: -x[1]) if round(v, 2)],
            "regions": _by_region(regions, cloud, month),
        }
    rate = conf.get("usd_krw")
    combined = None
    if rate and "aws" in out and "azure" in out and out["aws"]["currency"] == "USD" and out["azure"]["currency"] == "KRW":
        aws_krw = out["aws"]["total"] * float(rate)
        def both(field):   # 두 클라우드에 다 값이 있을 때만 더한다
            a, z = out["aws"][field], out["azure"][field]
            return round(a * float(rate) + z) if a is not None and z is not None else None
        combined = {"total_krw": round(aws_krw + out["azure"]["total"]), "rate": float(rate),
                    "rate_note": conf.get("usd_krw_note") or "", "prev_same_krw": both("prev_same"),
                    "prev_total_krw": both("prev_total"), "forecast_krw": both("forecast")}
    last = max((r["day"] for r in rows if r["day"][:7] == month and r["day"] < today), default=None)  # 오늘은 덜 들어온 값
    return {"month": month, "today": today, "past": past, "last_day": last, "clouds": out, "combined": combined,
            "spike_ratio": ratio}


def _by_region(regions, cloud, month):
    total = {}
    for r in regions or []:
        if r["cloud"] == cloud and r["day"][:7] == month:
            total[r["region"]] = total.get(r["region"], 0.0) + r["amount"]
    return [[reg, round(v, 2)] for reg, v in sorted(total.items(), key=lambda x: -x[1]) if round(v, 2)]


def monthly(rows, conf):
    """달마다 클라우드별 합계. 환율이 있으면 원으로 환산한 합계도 넣는다."""
    out = {}
    for r in rows:
        m = out.setdefault(r["day"][:7], {})
        m[r["cloud"]] = m.get(r["cloud"], 0.0) + r["amount"]
    rate = conf.get("usd_krw")
    res = []
    for month in sorted(out):
        aws, azure = out[month].get("aws"), out[month].get("azure")
        res.append({"month": month, "aws": round(aws, 2) if aws is not None else None,
                    "azure": round(azure) if azure is not None else None,
                    "aws_krw": round(aws * float(rate)) if rate and aws is not None else None})
    return res


def new_spikes(view, today, seen, days=3):
    """새로 알릴 비용 급증. 최근 며칠 것만, 이미 알린 것은 뺀다. 돌려주는 값: [(키, 제목, 설명)]"""
    since = (datetime.strptime(today, "%Y-%m-%d") - timedelta(days=days)).strftime("%Y-%m-%d")
    out = []
    for cloud, c in (view.get("clouds") or {}).items():
        for s in c["spikes"]:
            key = f"{cloud}/{s['day']}"
            if s["day"] >= since and key not in seen:
                name = {"aws": "AWS", "azure": "Azure"}.get(cloud, cloud)
                out.append((key, f"비용 급증: {name} {s['day']}",
                            f"{s['total']:,.2f} {c['currency']}. 앞선 7일 평균({s['avg']:,.2f})의 {s['times']}배. 가장 큰 서비스: {s['top']}"))
    return out


def unused_view(raw):
    """삭제 뒤 남은 자원. 클라우드마다 종류별 목록과 전체 개수."""
    if not raw:
        return None
    count = 0
    for cloud in ("aws", "azure"):
        for k in (raw.get(cloud) or {}).get("kinds") or []:
            count += len(k["items"])
    return {"at": raw.get("at"), "count": count, "aws": raw.get("aws"), "azure": raw.get("azure")}
