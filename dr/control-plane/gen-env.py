#!/usr/bin/env python3
"""
DR 설정 파일(dr-check.env · dr-verify.env) 자동 채우기. DR 실행 VM 에서 돈다(CI ci-configure.sh 가 부른다)

  사람이 값을 옮겨 적지 않는다. 인프라가 바뀌는 값(ID · 주소)만 IaC 결과에서 읽어 덮어쓰고,
  나머지(전략 · 임계값 · 앱 설정)는 파일에 있는 값 그대로 둔다. 파일이 없으면 *.env.example 에서 시작한다

  읽는 곳
    Azure  CI 가 넘긴 AZ_OUT(JSON, core · dr-switch state 의 output. 비밀 없음)
           + az 로 Log Analytics 작업 영역 ID
    AWS    S3 state 의 outputs: aws/10-network · aws/30-compute · aws/50-edge (VM IAM 역할이 이 세 개만 읽는다)
           20-data(비밀이 들어 있음)는 읽지 않고 RDS API 로 찾는다. ALB 는 EKS Ingress 와 ELB API
           AWS 역할이 아직 없으면(55 스택 apply 전) AWS 값은 건너뛴다
  덮어쓰기   DR_ENV_OVERRIDES(KEY=VALUE 줄들, 선택) 를 마지막에 적용한다. 예) DECLARE_WAIT_MIN=0, IGNORE_USERS="JJY"

  python3 dr/control-plane/gen-env.py <저장소 경로> [~/.dr-cp.env]
"""
import json, os, re, subprocess, sys, ipaddress

REPO = sys.argv[1] if len(sys.argv) > 1 else "."
DRCP_ENV = sys.argv[2] if len(sys.argv) > 2 else os.path.expanduser("~/.dr-cp.env")
BUCKET = os.environ.get("TF_STATE_BUCKET", "overtheuniverse-ticketservice-tfstate")
NAMESPACE = "overtheuniverse-ticketservice"
REGION = "ap-northeast-2"
CHECK = os.path.join(REPO, "dr/check/dr-check.env")
VERIFY = os.path.join(REPO, "dr/verify/dr-verify.env")
filled, skipped = [], []


def run(cmd, timeout=40):
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
        return r.stdout.strip() if r.returncode == 0 else ""
    except Exception:
        return ""


def jrun(cmd):
    out = run(cmd)
    try:
        return json.loads(out) if out else None
    except ValueError:
        return None


def load(path):
    if not os.path.exists(path):
        with open(path + ".example", encoding="utf-8") as f:
            return f.read().splitlines()
    with open(path, encoding="utf-8") as f:
        return f.read().splitlines()


def quote(v):
    v = str(v)
    return f'"{v}"' if re.search(r'[\s#$`"\']', v) else v


def setkv(lines, key, val, src):
    """KEY= 줄의 값만 바꾼다(뒤 주석은 남긴다). 값이 없으면 건너뛴다"""
    if val in (None, ""):
        skipped.append(f"{key} ({src} 없음)")
        return
    pat = re.compile(rf"^{re.escape(key)}=(.*?)(\s+#.*)?$")  # 값 = 뒤 주석(공백 + #) 앞까지
    for i, l in enumerate(lines):
        m = pat.match(l)
        if m:
            lines[i] = f"{key}={quote(val)}{m.group(2) or ''}"
            break
    else:
        lines.append(f"{key}={quote(val)}")
    filled.append(key)


def save(path, lines):
    with open(path, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")
    os.chmod(path, 0o600)


def s3_outputs(stack):
    st = jrun(["aws", "s3", "cp", f"s3://{BUCKET}/aws/{stack}/terraform.tfstate", "-", "--region", REGION])
    return {k: v.get("value") for k, v in (st or {}).get("outputs", {}).items()}


def first(d, *path):
    """map 출력({이름: {...}})의 첫 값에서 path 를 따라간다"""
    if isinstance(d, dict) and d and all(isinstance(v, dict) for v in d.values()) and path and path[0] not in d:
        d = next(iter(d.values()))
    for p in path:
        d = d.get(p) if isinstance(d, dict) else None
    return d


chk, ver = load(CHECK), load(VERIFY)
drcp = open(DRCP_ENV, encoding="utf-8").read().splitlines() if os.path.exists(DRCP_ENV) else []

# ---------------- Azure (CI 가 넘긴 output) ----------------
az = json.loads(os.environ.get("AZ_OUT") or "{}")
rg, appgw_ip = az.get("rg"), az.get("appgw_ip")
for lines in (chk,):
    setkv(lines, "AZURE_RG", rg, "azure/core")
    setkv(lines, "AZURE_MYSQL_NAME", az.get("mysql_name"), "azure/core")
    setkv(lines, "AZURE_MYSQL_ADMIN", az.get("mysql_admin"), "azure/core")
    setkv(lines, "SWITCH_URL", az.get("switch_url"), "azure/dr-switch")
setkv(ver, "AZ_RG", rg, "azure/core")
setkv(ver, "AZ_APPGW", az.get("appgw_name"), "azure/core")
setkv(ver, "AZ_KEYVAULT", az.get("kv_name"), "azure/core")
setkv(ver, "AZ_MYSQL_HOST", az.get("mysql_host"), "azure/core")
setkv(ver, "AZ_MYSQL_USER", az.get("mysql_admin"), "azure/core")
setkv(ver, "AZ_REDIS_HOST", az.get("redis_host"), "azure/core")
setkv(ver, "SWITCH_URL", az.get("switch_url"), "azure/dr-switch")
if rg:
    setkv(ver, "AZ_LA_WORKSPACE_ID",
          run(["az", "monitor", "log-analytics", "workspace", "list", "-g", rg, "--query", "[0].customerId", "-o", "tsv"]),
          "az Log Analytics")

# ---------------- AWS (state outputs + API) ----------------
if run(["aws", "sts", "get-caller-identity", "--region", "us-east-1", "--query", "Account", "--output", "text"]):
    net, comp, edge = s3_outputs("10-network"), s3_outputs("30-compute"), s3_outputs("50-edge")

    vpc_id, vpc_cidr = first(net.get("vpc"), "id"), first(net.get("vpc"), "cidr_block")
    vpc_dns = str(ipaddress.ip_network(vpc_cidr)[2]) if vpc_cidr else None
    # dr-watch 가 주입 규칙 수를 셀 NACL: public · db 서브넷에 연결된 것(dr/nacl-lib.sh 와 같은 기준). 다르면 둘 다 적는다
    acls = []
    for tier in ("public", "db"):
        subnets = [v.get("id") for k, v in (net.get("subnet") or {}).items() if k.startswith(tier + "-") and v.get("id")]
        out = run(["aws", "ec2", "describe-network-acls", "--region", REGION, "--filters",
                   "Name=association.subnet-id,Values=" + ",".join(subnets),
                   "--query", "NetworkAcls[].NetworkAclId", "--output", "text"]) if subnets else ""
        acls += [a for a in out.split() if a != "None" and a not in acls]
    nacl = " ".join(acls)
    eks = first(comp.get("eks"), "name")

    fq = edge.get("fqdn") or {}
    svc, origin = fq.get("service"), fq.get("origin")
    hc_origin = first(edge.get("health_check"), "id")
    drhc = edge.get("dr_health_check") or {}

    db = jrun(["aws", "rds", "describe-db-instances", "--region", REGION, "--db-instance-identifier", f"{NAMESPACE}-db-main",
               "--query", "DBInstances[0].{h:Endpoint.Address,id:DBInstanceIdentifier}", "--output", "json"]) or {}

    alb_host = run(["kubectl", "--context", os.environ.get("KCTX_AWS", "dr-aws"), "-n", "ticketing", "get", "ingress",
                    "-o", "jsonpath={.items[0].status.loadBalancer.ingress[0].hostname}"])
    tg = ""
    if alb_host:
        arn = run(["aws", "elbv2", "describe-load-balancers", "--region", REGION,
                   "--query", f"LoadBalancers[?DNSName=='{alb_host}'].LoadBalancerArn | [0]", "--output", "text"])
        if arn and arn != "None":
            tg = run(["aws", "elbv2", "describe-target-groups", "--region", REGION, "--load-balancer-arn", arn,
                      "--query", "TargetGroups[].TargetGroupArn", "--output", "text"]).replace("\t", " ")

    # dr-check
    setkv(chk, "APP_URL", svc and f"https://{svc}/healthz", "aws/50-edge fqdn")
    setkv(chk, "AZURE_READY_URL", svc and f"https://{svc}/healthz", "aws/50-edge fqdn")
    setkv(chk, "AWS_HEALTH_URL", origin and f"https://{origin}/api/health/writable", "aws/50-edge fqdn")
    setkv(chk, "CERT_HOST", svc, "aws/50-edge fqdn")
    setkv(chk, "AZURE_RESOLVE", svc and appgw_ip and f"{svc}:443:{appgw_ip}", "50-edge + azure/core")
    # public 서브넷 NACL 은 443 만 연다. ALB 주소로 http 를 부르면 늘 막혀 판단 3번이 "리전 장애"로 잘못 나온다
    # ALB 인증서는 aws-origin 이름이라 그 주소(CloudFront 를 거치지 않는 ALB 원본)로 부른다
    setkv(chk, "ALB_URL", origin and f"https://{origin}/api/health/writable", "aws/50-edge fqdn")
    setkv(chk, "R53_HC_AWS", hc_origin, "aws/50-edge health_check")
    setkv(chk, "R53_HC_SWITCH", drhc.get("switch"), "aws/50-edge dr_health_check")
    setkv(chk, "R53_HC_AZURE", drhc.get("azure"), "aws/50-edge dr_health_check")
    setkv(chk, "VPC_DNS", vpc_dns, "aws/10-network")
    setkv(chk, "RDS_HOST", db.get("h"), "RDS API")
    setkv(chk, "RDS_ID", db.get("id"), "RDS API")
    setkv(chk, "NACL_ID", nacl, "EC2 API")
    # dr-verify
    setkv(ver, "SERVICE_DOMAIN", svc, "aws/50-edge fqdn")
    setkv(ver, "AZURE_RESOLVE", svc and appgw_ip and f"{svc}:443:{appgw_ip}", "50-edge + azure/core")
    setkv(ver, "HC_AWS_SWITCH", drhc.get("switch"), "aws/50-edge dr_health_check")
    setkv(ver, "HC_AWS_CALC", drhc.get("aws_gate"), "aws/50-edge dr_health_check")
    setkv(ver, "HC_AZURE", drhc.get("azure"), "aws/50-edge dr_health_check")
    setkv(ver, "RDS_HOST", db.get("h"), "RDS API")
    setkv(ver, "RDS_ID", db.get("id"), "RDS API")
    setkv(ver, "VPC_ID", vpc_id, "aws/10-network")
    setkv(ver, "VPC_DNS", vpc_dns, "aws/10-network")
    setkv(ver, "ALB_TG_ARNS", tg, "ELB API")
    setkv(ver, "CW_APP_LOG_GROUP", eks and f"/aws/containerinsights/{eks}/application", "aws/30-compute")
    # ~/.dr-cp.env: 스위치 헬스 체크(switch.sh)
    if drcp:
        setkv(drcp, "SWITCH_HC_ID", drhc.get("switch"), "aws/50-edge dr_health_check")
        if eks:
            setkv(drcp, "EKS_CLUSTER", eks, "aws/30-compute")
else:
    skipped.append("AWS 값 전체 (AWS 역할을 아직 못 맡음: aws/55-dr-control-plane apply 전이면 정상)")

# ---------------- 덮어쓰기 (선택) ----------------
for raw in (os.environ.get("DR_ENV_OVERRIDES") or "").splitlines():
    raw = raw.strip()
    if not raw or raw.startswith("#") or "=" not in raw:
        continue
    k, v = raw.split("=", 1)
    v = v.strip().strip('"').strip("'")
    hit = False
    for lines in (chk, ver):
        if any(l.startswith(k + "=") for l in lines):
            setkv(lines, k, v, "DR_ENV_OVERRIDES"); hit = True
    if not hit:
        setkv(chk, k, v, "DR_ENV_OVERRIDES")

save(CHECK, chk)
save(VERIFY, ver)
if drcp:
    save(DRCP_ENV, drcp)

left = [l.split("=", 1)[0] for l in chk + ver if re.match(r"^[A-Z_]+=.*(<[^>]*>|xxxx|example\.com)", l)]
print(f"채움 {len(filled)}개: {' '.join(sorted(set(filled)))}")
if skipped:
    print("건너뜀: " + "; ".join(sorted(set(skipped))))
if left:
    print("아직 예시 값: " + " ".join(sorted(set(left))) + "  (점검 대상에서 빠졌으면(SKIP_CHECKS) 그대로 둬도 된다)")
