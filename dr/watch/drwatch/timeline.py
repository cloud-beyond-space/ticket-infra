"""스냅샷 두 장을 비교해 시간표 줄을 만든다(순수 함수)."""

LABELS = {
    "service": "서비스 헬스", "r53": "Route 53 헬스", "alb": "ALB 대상", "eks_nodes": "EKS 노드",
    "eks_pods": "AWS 앱 파드", "rds": "RDS", "aks_nodes": "AKS 노드", "aks_pods": "Azure 앱 파드",
    "mysql": "Azure MySQL", "appgw": "App Gateway",
}


def flatten(snapshot):
    """스냅샷에서 비교할 글자만 뽑는다."""
    svc = snapshot["service"]
    flat = {"service": f"{svc['text']} ({svc['responder']})"}
    for key, c in snapshot["cells"].items():
        flat[key] = c["text"]
    return flat


def diff(prev_flat, cur_flat, ts):
    events = []
    for key, new in cur_flat.items():
        old = prev_flat.get(key)
        if old is not None and old != new:
            events.append({"ts": ts, "key": key, "label": LABELS.get(key, key), "old": old, "new": new})
    return events


class Debouncer:
    """값이 2회 연속 같을 때만 바뀐 것으로 본다. 잠깐 튀는 값을 시간표에서 걸러 낸다."""

    def __init__(self, keys=("service",), needed=2):
        self.keys, self.needed = set(keys), needed
        self.stable, self.candidate = {}, {}

    def settle(self, flat):
        out = dict(flat)
        for key in self.keys & set(flat):
            value = flat[key]
            if key not in self.stable:
                self.stable[key] = value
            elif value != self.stable[key]:
                seen_value, seen = self.candidate.get(key, (None, 0))
                seen = seen + 1 if seen_value == value else 1
                self.candidate[key] = (value, seen)
                if seen >= self.needed:
                    self.stable[key] = value
                    self.candidate.pop(key)
            else:
                self.candidate.pop(key, None)
            out[key] = self.stable[key]
        return out
