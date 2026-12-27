import base64, hashlib, json, os, urllib.parse, urllib.request
import boto3

sm = boto3.client("secretsmanager")
_SECRET_CACHE = None

def get_secret():
    global _SECRET_CACHE
    if _SECRET_CACHE is None:
        resp = sm.get_secret_value(SecretId=os.environ["JIRA_SECRET_ARN"])
        _SECRET_CACHE = json.loads(resp["SecretString"])
    return _SECRET_CACHE

def jira_request(method, path, payload=None):
    sec = get_secret()
    token = base64.b64encode(f"{sec['email']}:{sec['api_token']}".encode()).decode()
    url = f"{sec['base_url'].rstrip('/')}{path}"
    data = json.dumps(payload).encode() if payload is not None else None
    req = urllib.request.Request(
        url, data=data, method=method,
        headers={
            "Authorization": f"Basic {token}",
            "Accept": "application/json",
            "Content-Type": "application/json",
        },
    )
    with urllib.request.urlopen(req, timeout=10) as r:
        body = r.read().decode()
        return json.loads(body) if body else {}

def should_skip_standby(alarm_name, reason, desc):
    text = f"{alarm_name} {reason} {desc}".lower()
    return "standby" in text and "manual activate required" in text

def adf_text(text):
    return {
        "type": "doc", "version": 1,
        "content": [{"type": "paragraph", "content": [{"type": "text", "text": text}]}],
    }

def build_body(event_obj):
    return (
        f"cloud: {event_obj['cloud']}\n"
        f"env: {event_obj['env']}\n"
        f"target: {event_obj['target']}\n"
        f"severity: {event_obj['severity']}\n"
        f"state: {event_obj['state']}\n"
        f"occurred_at: {event_obj['occurred_at']}\n"
        f"dashboard_or_log_url: {event_obj['dashboard_or_log_url']}\n"
        f"incident_key: {event_obj['incident_key']}"
    )

def decode_alarm(raw):
    for _ in range(2):
        if not isinstance(raw,str):break
        try:raw=json.loads(raw)
        except json.JSONDecodeError:return None
    if not isinstance(raw,dict) or not isinstance(raw.get('AlarmName'),str) or not raw['AlarmName'].strip():return None
    if raw.get('NewStateValue') not in ('ALARM','OK','INSUFFICIENT_DATA'):return None
    return raw

def lambda_handler(event, context):
    for record in event.get("Records", []):
        msg = decode_alarm(record["Sns"]["Message"])
        if msg is None:
            print("SKIP unsupported SNS message")
            continue
        alarm_name = msg.get("AlarmName", "unknown-alarm")
        new_state = msg.get("NewStateValue", "UNKNOWN")
        reason = msg.get("NewStateReason", "")
        desc = msg.get("AlarmDescription", "")
        region = msg.get("Region", "ap-northeast-2")

        if should_skip_standby(alarm_name, reason, desc):
            print(f"SKIP standby expected alarm: {alarm_name}")
            continue

        incident_key = f"aws:prod:{alarm_name}:{region}"
        label_key = "dr-key-" + hashlib.sha1(incident_key.encode()).hexdigest()[:12]
        event_obj = {
            "cloud": "aws",
            "env": "prod",
            "target": alarm_name,
            "severity": "P1" if "region-down" in alarm_name else "P2",
            "state": new_state,
            "occurred_at": msg.get("StateChangeTime", ""),
            "dashboard_or_log_url": f"https://console.aws.amazon.com/cloudwatch/home?region={region}#alarmsV2:alarm/{urllib.parse.quote(alarm_name)}",
            "incident_key": incident_key,
        }

        proj = os.environ["JIRA_PROJECT_KEY"]
        jql = urllib.parse.quote(
            f'project = "{proj}" AND labels = "{label_key}" AND statusCategory != Done ORDER BY created DESC'
        )
        found = jira_request("GET", f"/rest/api/3/search/jql?jql={jql}&fields=key,status")
        issues = found.get("issues", [])
        body_text = build_body(event_obj) + f"\nreason: {reason}"

        if issues:
            issue_key = issues[0]["key"]
            jira_request("POST", f"/rest/api/3/issue/{issue_key}/comment", {"body": adf_text(body_text)})
            if new_state == "OK" and os.environ.get("TRANSITION_ON_OK", "false").lower() == "true":
                tid = os.environ.get("OK_TRANSITION_ID")
                if tid:
                    jira_request("POST", f"/rest/api/3/issue/{issue_key}/transitions", {"transition": {"id": tid}})
        elif new_state == "ALARM":
            jira_request("POST", "/rest/api/3/issue", {
                "fields": {
                    "project": {"key": proj},
                    "issuetype": {"name": os.environ.get("JIRA_ISSUE_TYPE", "Bug")},
                    "summary": f"[AWS][{event_obj['severity']}] {alarm_name} ({new_state})",
                    "description": adf_text(body_text),
                    "labels": ["dr-alert", "aws", label_key],
                }
            })
    return {"statusCode": 200}
