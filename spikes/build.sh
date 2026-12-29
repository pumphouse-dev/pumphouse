#!/bin/bash
# Builds the named images at the same time, or all of them.
set -u
cd "$(dirname "$0")"
build() {
  local name=$1 dir=$1 args=""
  case $name in sandbox | runner) dir=beam args="--target $name" ;; esac
  gcloud builds submit "$dir" --config=cloudbuild.yaml --region=us-central1 -q \
    --service-account=projects/pumphouse-dev/serviceAccounts/spike-build@pumphouse-dev.iam.gserviceaccount.com \
    --gcs-source-staging-dir=gs://spike-pumphouse-dev-build/source \
    --substitutions="_NAME=$name,_ARGS=$args" >"${LOGS:-/tmp}/build-$name.log" 2>&1
  echo "$name exit=$? $(grep -E '^ID|DONE|SUCCESS|FAILURE' "${LOGS:-/tmp}/build-$name.log" | tail -1)"
}
for name in ${@:-proxy sandbox runner starter python-web node-web}; do build "$name" & done
wait
