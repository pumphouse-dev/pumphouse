#!/bin/bash
# Check E, controller half: the controller manages every image repository except those tagged as Pumphouse's own.
export CLOUDSDK_CORE_PROJECT=pumphouse-dev
SA=spike-controller@pumphouse-dev.iam.gserviceaccount.com
BASE=https://artifactregistry.googleapis.com/v1/projects/pumphouse-dev/locations/us-central1/repositories
TOKEN=$(gcloud auth print-access-token --impersonate-service-account=$SA 2>/dev/null)
[ -n "$TOKEN" ] || { echo "FAIL  cannot act as the controller"; exit 1; }
req() { curl -s --max-time 30 -o /tmp/spike-reply -w '%{http_code}' -X "$1" "$2" -H "Authorization: Bearer $TOKEN" -H 'content-type: application/json' ${3:+-d "$3"}; }
want() { # name, expected pattern, actual status
  [[ $3 =~ $2 ]] && echo "PASS  $1 ($3)" || echo "FAIL  $1 ($3) $(tr -d '\n' </tmp/spike-reply | cut -c1-250)"; }
grant() { echo "{\"policy\":{\"bindings\":[{\"role\":\"$1\",\"members\":[\"serviceAccount:spike-build@pumphouse-dev.iam.gserviceaccount.com\"]}]}}"; }
TAG=//artifactregistry.googleapis.com/projects/pumphouse-dev/locations/us-central1/repositories
want "creates a project repository" '^(200|409)$' "$(req POST "$BASE?repositoryId=spike-p-c-previews" '{"format":"DOCKER"}')"
sleep 5
want "sets who can publish to a project repository" '^200$' "$(req POST "$BASE/spike-p-c-previews:setIamPolicy" "$(grant roles/artifactregistry.writer)")"
want "lists a project's images" '^200$' "$(req GET "$BASE/spike-p-a-previews/packages")"
version=$(gcloud artifacts docker images list us-central1-docker.pkg.dev/pumphouse-dev/spike-p-a-previews/web --format='value(version)' --limit=1 2>/dev/null)
want "deletes a preview image" '^200$' "$(req DELETE "$BASE/spike-p-a-previews/packages/web/versions/$version?force=true")"
want "REFUSED: changes who can publish to Pumphouse's images" '^403$' "$(req POST "$BASE/spike-images:setIamPolicy" "$(grant roles/artifactregistry.writer)")"
want "REFUSED: reads Pumphouse's image repository" '^403$' "$(req GET "$BASE/spike-images/packages")"
want "REFUSED: deletes one of Pumphouse's images" '^403$' "$(req DELETE "$BASE/spike-images/packages/starter")"
want "REFUSED: deletes Pumphouse's image repository" '^403$' "$(req DELETE "$BASE/spike-images")"
binding=$(gcloud resource-manager tags bindings list --parent=$TAG/spike-images --location=us-central1 --format='value(name)' 2>/dev/null)
[ -n "$binding" ] || echo "FAIL  Pumphouse's image repository has no tag"
want "REFUSED: removes the tag that protects Pumphouse's images" '^403$' "$(req DELETE "https://us-central1-cloudresourcemanager.googleapis.com/v3/$binding")"
want "REFUSED: changes the CI identity rules" '^403$' "$(curl -s --max-time 30 -o /tmp/spike-reply -w '%{http_code}' -X PATCH "https://iam.googleapis.com/v1/projects/pumphouse-dev/locations/global/workloadIdentityPools/spike-github?updateMask=description" -H "Authorization: Bearer $TOKEN" -H 'content-type: application/json' -d '{"description":"x"}')"
want "REFUSED: changes project permissions" '^403$' "$(curl -s --max-time 30 -o /tmp/spike-reply -w '%{http_code}' -X POST "https://cloudresourcemanager.googleapis.com/v1/projects/pumphouse-dev:getIamPolicy" -H "Authorization: Bearer $TOKEN" -H 'content-type: application/json' -d '{}')"
want "deletes a project repository" '^200$' "$(req DELETE "$BASE/spike-p-c-previews")"
rm -f /tmp/spike-reply
