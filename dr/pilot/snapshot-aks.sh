#!/usr/bin/env bash
# 지금 AKS(웜, 대기 상태)에 떠 있는 ticketing 앱 매니페스트를 떠서 파일럿 재생성 때 다시 넣을 수 있게 한다
#   앱 저장소에 AKS overlay(k8s/overlays/aks-standby)가 없어서 쓰는 대안이다. Azure 팀 overlay 를 받으면 그걸 쓴다
#
#   bash dr/pilot/snapshot-aks.sh [출력 폴더]     기본: ~/dr-work/aks-standby-snapshot
#   export PILOT_APP_OVERLAY=~/dr-work/aks-standby-snapshot   → pilot.sh up 이 kubectl apply -k 로 넣는다
#
# 담는 것: Deployment · StatefulSet · Service · Ingress · ConfigMap · ServiceAccount · SecretProviderClass · PDB · HPA · NetworkPolicy · Role · RoleBinding
# 빼는 것: Secret(비밀값. CSI 가 Key Vault 에서 다시 만든다), Pod(mysql-toolbox 등), Job, 상태 · 클러스터가 붙이는 필드
# 반드시 평소 대기 상태(Azure backend 1 이하)에서 뜬다. 승격 중에 뜨면 backend 2 가 담겨 복제본 DB 에 앱이 붙는다
set -euo pipefail
KCTX=${KCTX_AZURE:-dr-azure}; NS=${APP_NS:-ticketing}
OUT=${1:-$HOME/dr-work/aks-standby-snapshot}
k() { kubectl --context "$KCTX" -n "$NS" --request-timeout=20s "$@"; }

b=$(k get deploy backend -o jsonpath='{.spec.replicas}')
[ "${b:-0}" -le 1 ] || { echo "오류: Azure backend 가 $b 개다. 대기 상태(1 이하)에서만 뜬다" >&2; exit 1; }

mkdir -p "$OUT"; rm -f "$OUT"/*.json "$OUT"/kustomization.yaml
kinds="deployments statefulsets services ingresses configmaps serviceaccounts secretproviderclasses.secrets-store.csi.x-k8s.io poddisruptionbudgets horizontalpodautoscalers networkpolicies roles rolebindings"
for kind in $kinds; do
  k get "$kind" -o json 2>/dev/null || echo '{"items":[]}'
done | python3 -c '
import json, sys, os
out = sys.argv[1]
dec = json.JSONDecoder(); s = sys.stdin.read(); i = 0; files = []
drop_ann = {"kubectl.kubernetes.io/last-applied-configuration", "deployment.kubernetes.io/revision"}
while i < len(s):
    while i < len(s) and s[i].isspace(): i += 1
    if i >= len(s): break
    doc, i = dec.raw_decode(s, i)
    for o in doc.get("items", []):
        kind, name = o["kind"], o["metadata"]["name"]
        if kind == "ConfigMap" and name == "kube-root-ca.crt": continue
        if kind == "ServiceAccount" and name == "default": continue
        if o["metadata"].get("ownerReferences"): continue          # 다른 리소스가 만든 것
        m = o["metadata"]
        for f in ("uid","resourceVersion","creationTimestamp","generation","managedFields","selfLink"): m.pop(f, None)
        ann = {k: v for k, v in (m.get("annotations") or {}).items() if k not in drop_ann}
        if ann: m["annotations"] = ann
        else: m.pop("annotations", None)
        o.pop("status", None)
        sp = o.get("spec", {})
        if kind == "Service":
            for f in ("clusterIP","clusterIPs"): sp.pop(f, None)
        if kind == "ServiceAccount": o.pop("secrets", None)
        fn = f"{kind.lower()}-{name}.json"
        json.dump(o, open(os.path.join(out, fn), "w"), ensure_ascii=False, indent=1)
        files.append(fn)
json.dump({"apiVersion":"v1","kind":"Namespace","metadata":{"name":"ticketing"}}, open(os.path.join(out,"namespace-ticketing.json"),"w"), indent=1)
files.append("namespace-ticketing.json")
files.sort()
with open(os.path.join(out, "kustomization.yaml"), "w") as f:
    f.write("# snapshot-aks.sh 가 AKS 대기 상태에서 뜬 매니페스트. 비밀값 없음\napiVersion: kustomize.config.k8s.io/v1beta1\nkind: Kustomization\nnamespace: ticketing\nresources:\n")
    for fn in files: f.write(f"- {fn}\n")
print(len(files), "개 저장:", out)
for fn in files: print("  " + fn)
' "$OUT"
kubectl kustomize "$OUT" >/dev/null && echo "kustomize 확인 OK"
grep -l '"kind": "Secret"' "$OUT"/*.json 2>/dev/null && { echo "오류: Secret 이 섞였다" >&2; exit 1; } || true
echo "다음: export PILOT_APP_OVERLAY=$OUT"
