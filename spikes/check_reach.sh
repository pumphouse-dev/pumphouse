#!/bin/bash
# Checks B and C: what each kind of pod can reach. The control pod has no rules, and shows which targets answer.
cd "$(dirname "$0")"
ip() { kubectl get pod -n "$1" "$2" -o jsonpath="{.status.$3}"; }
proxy=$(kubectl get svc -n spike-egress proxy -o jsonpath='{.spec.clusterIP}')
node=$(ip spike-runs sandbox-1 hostIP)
targets=(proxy=$proxy:3128 own-runner=$(ip spike-runs runner-1 podIP):8080 other-runner=$(ip spike-runs runner-c1 podIP):8080
  sandbox-1=$(ip spike-runs sandbox-1 podIP):8080 sandbox-1-other-port=$(ip spike-runs sandbox-1 podIP):9090 other-sandbox=$(ip spike-runs sandbox-c1 podIP):8080
  a-preview=$(ip spike-p-a-preview python podIP):8080 a-other-preview=$(ip spike-p-a-preview starter podIP):8080 b-preview=$(ip spike-p-b-preview python podIP):8080
  cluster-api=34.118.224.1:443 cluster-api-public=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}' | sed 's|https://||'):443 cluster-api-private=10.10.0.2:443
  metadata=169.254.169.254:80 metadata-server=169.254.169.252:988 kubelet=$node:10250 kubelet-read=$node:10255
  dns-service=dns:34.118.224.10 dns-node=dns:169.254.20.10 dns-node-tcp=169.254.20.10:53 dns-google=dns:8.8.8.8 npm-direct=104.16.2.34:443 pypi-direct=151.101.0.223:443)
run() { kubectl exec -i -n "$1" "$2" -- python3 - "${targets[@]}" < probe_reach.py > "/tmp/spike-reach-$3" 2>&1; }
run spike-control control control & run spike-edge router router & run spike-runs sandbox-1 sandbox-1 & run spike-runs sandbox-c1 sandbox-c1 & run spike-p-a-preview python preview &
wait
python3 - <<'P'
who = ["control", "router", "sandbox-1", "sandbox-c1", "preview"]
rows = {}
for w in who:
    for line in open(f"/tmp/spike-reach-{w}"):
        if "\t" in line:
            name, result = line.rstrip("\n").split("\t", 1)
            rows.setdefault(name, {})[w] = result.split(" ")[0]
print("%-22s" % "" + "".join("%-12s" % w for w in who))
for name, got in rows.items():
    print("%-22s" % name + "".join("%-12s" % got.get(w, "?") for w in who))
P
# The runner image has no Python, so runners use bash.
for r in runner-1 runner-c1; do for t in "${targets[@]}"; do name=${t%%=*}; a=${t#*=}; case $a in dns:*) continue ;; esac
  (kubectl exec -n spike-runs $r -- timeout 4 bash -c "</dev/tcp/${a%:*}/${a##*:}" >/dev/null 2>&1 && echo "$r $name open" || echo "$r $name blocked") & done; wait; done | sort | awk '{k=$1; o[k" "$3]=o[k" "$3]" "$2} END {for (i in o) print i":"o[i]}' | sort
