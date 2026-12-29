#!/bin/bash
# Deletes everything the milestone 0 checks created, and then lists anything that is left.
export CLOUDSDK_CORE_PROJECT=pumphouse-dev
cd "$(dirname "$0")"
R=us-central1
quiet() { "$@" -q >/dev/null 2>&1 && echo "deleted: ${*: -2}" || echo "not deleted: $*"; }
(cd github && python3 -c '
from app import *
for name in ("spike-a", "spike-b", "spike-rules"):
    print("GitHub repo", name, call("DELETE", f"/repos/{ORG}/{name}", token())[0])') &
quiet gcloud container clusters delete spike-cluster --region=$R &
for r in images p-a-previews p-a-releases p-b-previews p-b-releases; do quiet gcloud artifacts repositories delete spike-$r --location=$R & done
for s in spike-gemini-key spike-other-secret; do quiet gcloud secrets delete $s & done
quiet gcloud storage rm -r gs://spike-pumphouse-dev-build &
quiet gcloud iam workload-identity-pools delete spike-github --location=global &
wait
# Project permissions go before the identities that hold them, one at a time, because parallel edits collide.
for pair in spike-controller:projects/pumphouse-dev/roles/spike_controller spike-build:roles/logging.logWriter spike-nodes:roles/container.defaultNodeServiceAccount; do
  quiet gcloud projects remove-iam-policy-binding pumphouse-dev --member=serviceAccount:${pair%%:*}@pumphouse-dev.iam.gserviceaccount.com --role=${pair#*:} --all
done
for r in spike_controller spike_controller_create; do quiet gcloud iam roles delete $r --project=pumphouse-dev; done
for s in build nodes runner controller; do quiet gcloud iam service-accounts delete spike-$s@pumphouse-dev.iam.gserviceaccount.com; done
quiet gcloud resource-manager tags values delete pumphouse-dev/spike-kind/platform
quiet gcloud resource-manager tags keys delete pumphouse-dev/spike-kind
quiet gcloud compute networks subnets delete spike-subnet --region=$R
quiet gcloud compute networks delete spike-net
echo "== left over"
gcloud container clusters list --format='value(name)'
gcloud artifacts repositories list --format='value(name)' 2>/dev/null
gcloud secrets list --format='value(name)'
gcloud storage buckets list --format='value(name)'
gcloud compute instances list --format='value(name)'
gcloud compute disks list --format='value(name)'
gcloud compute networks list --format='value(name)'
gcloud compute firewall-rules list --format='value(name)' | grep -iE 'spike|gke'
gcloud iam service-accounts list --format='value(email)'
gcloud iam workload-identity-pools list --location=global --format='value(name)'
gcloud iam roles list --project=pumphouse-dev --format='value(name)'
gcloud projects get-iam-policy pumphouse-dev --format=json | grep -iE 'spike|deleted:'
echo "== end"
