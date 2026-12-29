#!/bin/bash
# Prints one project pod. Usage: project.sh <namespace> <name> <image> <proxy address> <memory>
# SPOT=1 puts it on a Spot node.
spot=""
[ -n "${SPOT:-}" ] && spot="nodeSelector: {cloud.google.com/gke-spot: \"true\"}"
cat <<Y
apiVersion: v1
kind: Pod
metadata: {name: $2, namespace: $1, labels: {role: project}}
spec:
  runtimeClassName: gvisor
  $spot
  automountServiceAccountToken: false
  enableServiceLinks: false
  terminationGracePeriodSeconds: 5
  securityContext: {runAsNonRoot: true, runAsUser: 10001, seccompProfile: {type: RuntimeDefault}}
  containers:
    - name: web
      image: us-central1-docker.pkg.dev/pumphouse-dev/spike-images/$3
      securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}}
      env:
        - {name: PORT, value: "8080"}
        - {name: HTTPS_PROXY, value: "http://$4:3128"}
        - {name: https_proxy, value: "http://$4:3128"}
        - {name: NODE_USE_ENV_PROXY, value: "1"}
      readinessProbe: {httpGet: {path: /, port: 8080}, periodSeconds: 2}
      resources: {requests: {cpu: 50m, memory: $5, ephemeral-storage: 1Gi}}
Y
