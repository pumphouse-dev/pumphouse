#!/bin/bash
# Prints one run: a sandbox, the rule that pairs it with its runner, and the runner.
# Usage: run.sh sandbox|runner <run id> <proxy address> [sandbox address] [full]
kind=$1 id=$2 proxy=$3 address=${4:-} full=${5:-}
repo=us-central1-docker.pkg.dev/pumphouse-dev/spike-images
common="runtimeClassName: gvisor
  restartPolicy: Never
  enableServiceLinks: false
  terminationGracePeriodSeconds: 5
  nodeSelector: {cloud.google.com/gke-spot: \"true\"}
  securityContext: {runAsNonRoot: true, runAsUser: 10001, seccompProfile: {type: RuntimeDefault}}"
# COLD=1 keeps the sandbox off any node that already has one, so it always waits for a new node.
spread=""
[ -n "${COLD:-}" ] && spread="affinity: {podAntiAffinity: {requiredDuringSchedulingIgnoredDuringExecution: [{topologyKey: kubernetes.io/hostname, labelSelector: {matchLabels: {role: sandbox}}}]}}"
if [ "$kind" = sandbox ]; then cat <<Y
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: run-$id, namespace: spike-runs, labels: {run: "$id"}}
spec:
  podSelector: {matchLabels: {run: "$id", role: sandbox}}
  policyTypes: [Ingress]
  ingress: [{from: [{podSelector: {matchLabels: {run: "$id", role: runner}}}], ports: [{port: 8080}]}]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: run-$id-out, namespace: spike-runs, labels: {run: "$id"}}
spec:
  podSelector: {matchLabels: {run: "$id", role: runner}}
  policyTypes: [Egress]
  egress: [{to: [{podSelector: {matchLabels: {run: "$id", role: sandbox}}}], ports: [{port: 8080}]}]
---
apiVersion: v1
kind: Pod
metadata: {name: sandbox-$id, namespace: spike-runs, labels: {run: "$id", role: sandbox}}
spec:
  $common
  $spread
  automountServiceAccountToken: false
  containers:
    - name: sandbox
      image: $repo/sandbox
      securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}}
      env:
        - {name: HTTPS_PROXY, value: "http://$proxy:3128"}
        - {name: https_proxy, value: "http://$proxy:3128"}
        - {name: NODE_USE_ENV_PROXY, value: "1"}
      resources: {requests: {cpu: "1", memory: 4Gi, ephemeral-storage: 5Gi}, limits: {memory: 4Gi, ephemeral-storage: 5Gi}}
Y
else cat <<Y
apiVersion: v1
kind: Pod
metadata: {name: runner-$id, namespace: spike-runs, labels: {run: "$id", role: runner}}
spec:
  $common
  serviceAccountName: runner
  automountServiceAccountToken: false
  containers:
    - name: runner
      image: $repo/runner
      securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}}
      env:
        - {name: SANDBOX_URL, value: "http://$address:8080"}
        - {name: SPIKE_PROJECT, value: pumphouse-dev}
        $([ -n "$full" ] && echo '- {name: SPIKE_FULL, value: "1"}')
        $([ -n "${MODEL:-}" ] && echo "- {name: SPIKE_MODEL, value: $MODEL}")
      resources: {requests: {cpu: 500m, memory: 1Gi, ephemeral-storage: 1Gi}, limits: {memory: 1Gi, ephemeral-storage: 1Gi}}
Y
fi
