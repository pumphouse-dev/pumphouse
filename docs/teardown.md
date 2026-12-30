# Removing the installation

This removes everything that Pumphouse runs or stores, in the order that the [spec](changes/0000/spec.md#full-teardown) gives. **It cannot be undone.** Every project, its code on GitHub, its sites, and the whole history are gone for good, and there are no backups.

It takes about an hour, most of it waiting.

These are left in place: the domain registration, the Google Cloud projects, the GitHub organization with its GitHub App and OAuth app, the marketing site, and any forks that other people made. Afterward, the domain shows no offline page, and the bare domain no longer leads to the marketing site.

## Before you start

You need the owner's Google, GitHub, and Cloudflare accounts, and a terminal in this repo that is signed in the way it is for `make up`. Keep your copy of `installation.yaml` until the end.

Copy anything you want to keep. A project's repo is an ordinary GitHub repo, so `git clone --mirror` keeps its code and all of its branches.

Run this once in each new terminal:

```sh
export PROJECT=$(sed -n 's/^google_project: *//p' installation.yaml | tr -d '"')
export REGION=$(sed -n 's/^region: *//p' installation.yaml | tr -d '"')
export ORGANIZATION=$(sed -n 's/^organization: *//p' installation.yaml | tr -d '"')
export KUBECONFIG="$PWD/_build/pumphouse-kubeconfig"
destroy() { terraform -chdir="infra/$1" destroy -var-file="$PWD/_build/$1.auto.json"; }
```

`destroy` lists what Terraform is about to remove, and waits for `yes`. The files in `_build` come from the last `make up` on this computer. If they are missing, run `make up` first.

## 1. Delete every project

List the projects, and delete each one. Each command waits until the project's repo, sites, images, and records are gone.

```sh
gh repo list "$ORGANIZATION" --limit 200
make destroy PROJECT=<name>
```

The list also has this repo, `pumphouse`, which stays.

**If the app cannot run,** delete the repos and the images by hand. Destroying the cluster in step 3 removes the sites.

```sh
gh repo delete "$ORGANIZATION/<name>"
gcloud artifacts repositories list --location="$REGION" --project="$PROJECT" --format='value(name.basename())'
gcloud artifacts repositories delete p-<name>-previews --location="$REGION" --project="$PROJECT"
gcloud artifacts repositories delete p-<name>-releases --location="$REGION" --project="$PROJECT"
```

`gh` needs permission to delete repos, which `gh auth refresh --scopes delete_repo` adds. The repository named `pumphouse` holds Pumphouse's own images, and goes in step 4.

## 2. Take the installation offline

```sh
make offline
```

## 3. Destroy the `platform` stack

This removes the cluster and everything in it. It takes 10 to 15 minutes.

```sh
destroy platform
```

If it stops with an error, run it again. Google can take a few minutes to let go of a network that a cluster used.

**If the cluster does not answer,** Terraform cannot remove what is inside it one by one. Make it forget those objects, because they go with the cluster, and try again:

```sh
terraform -chdir=infra/platform state list | grep '^kubernetes_' | while read -r object; do terraform -chdir=infra/platform state rm "$object"; done
destroy platform
```

## 4. Destroy the `data` stack

The database's disk is protected, so Terraform refuses until you remove the line that says so. **This is the last moment when the database still exists.**

```sh
perl -ni -e 'print unless /prevent_destroy/' infra/data/main.tf
git diff infra/data/main.tf
destroy data
git restore infra/data/main.tf
```

The diff shows one removed line, `lifecycle { prevent_destroy = true }`.

Google never deletes a key ring, so an empty one named `pumphouse` stays. Its key's versions are destroyed after 30 days, and cost 6 cents each per month until then. The name of the identity pool, `pumphouse-ci`, also stays taken for 30 days. To install Pumphouse again, use a new Google Cloud project.

## 5. Destroy the `edge` stack

This removes the Worker, the tunnel, the CAPTCHA, and the DNS records for the domain and everything under it that Pumphouse made. Records that you made yourself stay.

```sh
destroy edge
```

If Cloudflare says that the tunnel still has connections, wait five minutes and run it again.

## 6. Delete Terraform's state

Do this only after all three stacks are gone, because without the state Terraform no longer knows what it made. Each of these should print nothing:

```sh
for stack in edge data platform; do terraform -chdir="infra/$stack" state list; done
```

Then delete the bucket with every version of the state in it:

```sh
gcloud storage rm --recursive "gs://$PROJECT-pumphouse-state"
```

## 7. Check what is left

Something that is forgotten here keeps costing money. Apart from the headings, these commands should list nothing, except for a disk or address that belongs to something else of yours:

```sh
gcloud container clusters list --project="$PROJECT"
gcloud compute instances list --project="$PROJECT"
gcloud compute disks list --project="$PROJECT"
gcloud compute addresses list --project="$PROJECT"
gcloud compute forwarding-rules list --project="$PROJECT"
gcloud artifacts repositories list --project="$PROJECT"
gcloud storage buckets list --project="$PROJECT" --format='value(name)'
gcloud secrets list --project="$PROJECT"
gcloud kms keys versions list --key=github-app --keyring=pumphouse --location="$REGION" --project="$PROJECT" --filter='state=ENABLED OR state=DISABLED'
```

The same for Cloudflare. The first three should print nothing about Pumphouse, and the last one shows the DNS records that are left:

```sh
ACCOUNT="https://api.cloudflare.com/client/v4/accounts/$(sed -n 's/^ *account_id: *//p' installation.yaml | tr -d '"')"
ZONE="https://api.cloudflare.com/client/v4/zones/$(sed -n 's/^ *zone_id: *//p' installation.yaml | tr -d '"')"
cloudflare() { curl --silent --show-error --config <(printf 'header = "Authorization: Bearer %s"\n' "$CLOUDFLARE_API_TOKEN") "$@"; }
cloudflare "$ACCOUNT/cfd_tunnel?is_deleted=false" | jq -r '.result[].name'
cloudflare "$ACCOUNT/workers/scripts" | jq -r '.result[].id'
cloudflare "$ACCOUNT/storage/kv/namespaces" | jq -r '.result[].title'
cloudflare "$ZONE/dns_records" | jq -r '.result[] | "\(.type) \(.name) \(.content)"'
```

And for GitHub, where only this repo and your own should be left:

```sh
gh repo list "$ORGANIZATION" --limit 200
```

Two days later, open **Billing → Reports** in the Google Cloud console, group by SKU, and see that the last full day cost nothing.

## 8. Take away access

What is left can no longer do anything, but its credentials still exist. Delete them if you do not plan to install Pumphouse again:

- On GitHub, the App and the OAuth app, in the organization's **Settings → Developer settings**.
- In Google AI Studio, the Gemini API key.
- In Cloudflare, the API token, in **My Profile → API Tokens**.
- On this computer, `installation.yaml`, `_build`, and any file that holds these secrets, such as `.envrc`.
