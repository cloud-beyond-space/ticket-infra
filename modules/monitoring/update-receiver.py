"""Preview by default. Changes only the active monitoring ConfigMap. No restart."""
import argparse, json, subprocess, pathlib, datetime, yaml
p=argparse.ArgumentParser()
p.add_argument("context")
p.add_argument("--apply",action="store_true")
a=p.parse_args()
def k(*args):
    return json.loads(subprocess.check_output(["kubectl","--context",a.context,"-n","monitoring",*args,"-o","json"]))
def check(test):
    if not test: raise SystemExit("Unexpected cluster/configuration. No further actions.")
ctx=k("config","view","--minify")["contexts"][0]
check(ctx["name"]==a.context and ctx["context"]["cluster"] in ["arn:aws:eks:ap-northeast-2:034456343414:cluster/overtheuniverse-ticketservice-eks-main","OverTheUniverse-TicketService-dev-aks-main"])
d=k("get","deployment","ticket-warm-monitor")
name=next(v["configMap"]["name"] for v in d["spec"]["template"]["spec"]["volumes"] if v["name"]=="config")
check(name.startswith("ticket-warm-config-"))
cm=k("get","configmap",name)
old=cm["data"]["alertmanager.yml"]
new=pathlib.Path(__file__).with_name("base").joinpath("alertmanager.yml").read_text(encoding="utf8")
check(yaml.safe_load(new)["receivers"]==[{"name":"local-only"}] and "webhook" not in new)
if yaml.safe_load(old)==yaml.safe_load(new):raise SystemExit(0)
r=yaml.safe_load(old)
check(r["route"].get("receiver")=="dr-webhook" and not r["route"].get("routes") and r["receivers"]==[{"name":"dr-webhook","webhook_configs":[{"url_file":"/receiver/url","send_resolved":True,"http_config":{"follow_redirects":False}}]}])
print(a.context,name,"dr-webhook -> local-only")
if not a.apply:raise SystemExit(0)
backup=pathlib.Path(name+"-"+datetime.datetime.now().strftime("%Y%m%d%H%M%S")+".backup.yml")
with backup.open("x",encoding="utf8") as f:f.write(old)
patch={"metadata":{"resourceVersion":cm["metadata"]["resourceVersion"]},"data":{"alertmanager.yml":new}}
k("patch","configmap",name,"--type=merge","-p",json.dumps(patch))
check(k("get","configmap",name)["data"]==dict(cm["data"],**{"alertmanager.yml":new}))
print("Saved. Reload or restart Alertmanager separately after approval if already running.")
