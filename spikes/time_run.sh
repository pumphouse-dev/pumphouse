#!/bin/bash
# Prints the time from requesting each run to its first command's result. Give one id per run.
# COLD=1 makes every sandbox wait for a new node.
cd "$(dirname "$0")"
proxy=$(kubectl get svc -n spike-egress proxy -o jsonpath='{.spec.clusterIP}')
one() {
  local id=$1 start ip="" line
  start=$(python3 -c 'import time;print(int(time.time()*1000))')
  k8s/run.sh sandbox "$id" "$proxy" | kubectl apply -f - >/dev/null 2>&1
  until [ -n "$ip" ]; do ip=$(kubectl get pod -n spike-runs "sandbox-$id" -o jsonpath='{.status.podIP}' 2>/dev/null); [ $((SECONDS)) -gt 600 ] && break; sleep 0.5; done
  k8s/run.sh runner "$id" "$proxy" "$ip" | kubectl apply -f - >/dev/null 2>&1
  until line=$(kubectl logs -n spike-runs "runner-$id" 2>/dev/null | grep ' first_command '); do [ $SECONDS -gt 600 ] && break; sleep 1; done
  kubectl get pod -n spike-runs "sandbox-$id" "runner-$id" -o json | START=$start LINE="$line" python3 -c '
import json, os, sys, datetime
start = int(os.environ["START"]) / 1000
line = os.environ["LINE"].split(" ", 3)
at = lambda t: t and round(datetime.datetime.fromisoformat(t.replace("Z", "+00:00")).timestamp() - start)
total = round(int(line[1]) / 1000 - start, 1) if len(line) > 1 else "never"
out = []
for pod in json.load(sys.stdin)["items"]:
    seen = {c["type"]: at(c["lastTransitionTime"]) for c in pod["status"]["conditions"] if c["status"] == "True"}
    out.append("%s scheduled=%ss ready=%ss node=%s" % (pod["metadata"]["name"], seen.get("PodScheduled"), seen.get("Ready"), pod["spec"].get("nodeName", "")[-9:]))
print("first command after", total, "s |", " | ".join(out), "|", line[-1][:70])'
}
for id in "$@"; do one "$id" & done
wait
