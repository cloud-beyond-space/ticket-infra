"""경보가 ALARM으로 바뀌는 순간을 잡는다. 화면은 확인하지 않은 기록을 팝업으로 띄운다."""


def key(alarm):
    return f"{alarm['region']}/{alarm['name']}"


def firing(alarms):
    return [a for a in alarms or [] if a["state"] == "ALARM"]


def newly_firing(prev_states, alarms):
    """prev_states: 직전 조회의 {키: 상태}. 처음 보는 경보가 이미 ALARM이면 그것도 새로 울린 것으로 본다.

    돌려주는 값: (새로 울린 경보 목록, 이번 상태). 조회에 실패한 회차(alarms가 None)는 상태를 그대로 둔다.
    """
    if alarms is None:
        return [], prev_states
    states = {key(a): a["state"] for a in alarms}
    fresh = [a for a in alarms if a["state"] == "ALARM" and prev_states.get(key(a)) != "ALARM"]
    return fresh, states
