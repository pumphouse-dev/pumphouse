# Milestone 0: results of the platform checks

Run on 2026-12-29 in the installation's Google Cloud project, in `us-central1`. The prototypes were in `spikes/`, which was deleted at the end of milestone 1 and can still be read [in the history](https://github.com/pumphouse-dev/pumphouse/tree/6e62d0e/spikes), and the checks are defined in the [build plan](changes/0000/build.md#milestone-0-platform-checks). Everything the checks created in Google Cloud and GitHub was deleted afterward with `spikes/teardown.sh`.

| Check | Result | What changed |
| ----- | ------ | ------------ |
| A. Outbound proxy | Passed with Squid | Three settings that Squid needs to be safe |
| B. Sandbox isolation | Passed | A first command takes about 2 minutes 16 seconds when a new node is needed, and 9 to 13 seconds otherwise. The owner accepted this on 2026-12-29. |
| C. gVisor everywhere | Passed, within the cost estimates | A disk quota limited the cluster to five nodes, and was raised |
| D. Gemini API | Fallback needed: the paid tier | Tool calls work with `store: false`, including on the default model, but the free tier allows too few requests. |
| E. Image publishing rules | Passed with a different rule for the controller | The controller is limited by a resource tag, not by repository names |
| F. GitHub rules | Passed | Nothing |

## Versions

GKE Autopilot 1.36.6-gke.1146000 (regular channel, Dataplane V2), Squid 7.8 on Alpine 3.25, Elixir 1.20.5 on OTP 28, Python 3.14, Node 26.15.1, Bandit 1.16.0, Req 0.7.5, Gemini Interactions API `v1beta`.

## A. Outbound proxy

`spikes/probe_proxy.py` ran in a sandbox whose DNS was blocked, and all 18 cases passed. npm, pip, and Node's own `fetch` worked. A pod without network rules reached the same outside hosts, including `cdnjs.cloudflare.com` on an address of `registry.npmjs.org`, so the refusals came from the proxy.

A plain configuration is not safe. Step 1.11 must keep these:

- **Missing TLS name.** Squid's `ssl::server_name` falls back to the CONNECT host when a client sends no TLS name, so an approved host passes without one. A small helper refuses these. Squid adds a field of its own to the helper's input, so the helper must read only the first word. The first version did not, and let these requests through.
- **Reverse DNS.** `dstdomain` needs the `-n` flag. Without it, Squid looks up the name of a bare IP address and trusts the answer, which the owner of the address controls.
- **Private addresses.** Squid refuses names that lead to private addresses, and the proxy's network rule refuses them again.

Squid answers a refused CONNECT with an error page under its own certificate. Programs therefore report an untrusted certificate and not a refusal, which the sandbox's instructions to agents should explain.

## B. Sandbox isolation

`spikes/check_reach.sh` tried 23 targets from two sandboxes, a preview, a stand-in router, and a pod without rules, and 19 of them from two runners, whose image cannot run the DNS tests.

- A sandbox reached only the proxy. The other runner, the other sandbox, previews, the cluster API, the metadata server, the node, DNS, and the internet were all blocked.
- Only a sandbox's own runner could reach it, and only on the command server's port.
- The sandbox had no credentials, no Linux capabilities, and no root user.

| Start | Time from request to first command |
| ----- | ---------------------------------- |
| New Spot node | 136 s and 137 s. About 80 s is the node, 25 s is the sandbox, and the rest is the runner. |
| Ready node that already has the images | 9 s, 12 s, 12 s, and 13 s |

One further cold start waited more than six minutes, because of the disk quota below.

For step 1.11:

- Autopilot answers DNS from a cache on each node, at `169.254.20.10`. A network rule that names only the DNS pods blocks all lookups.
- Runners can reach the cluster API's public address, because they can reach any public address on port 443. They have no Kubernetes credentials.

## C. gVisor everywhere

The starter project, a Python app, a Node app, and the runner all ran under gVisor. The runner read its own secret, was refused another one, and cloned a repo. npm and pip installs worked from project pods. Previews reached only the proxy, and only the router reached them.

Autopilot accepted gVisor pods as small as 50m CPU and 64 MiB without raising their size. Costs use the prices from Google's billing API on the same day.

| Pod | Size | Cost | Spec's estimate |
| --- | ---- | ---- | --------------- |
| Production | 50m CPU, 128 to 256 MiB | $2.11 to $2.56 per month | $3 per month |
| Staging or preview | 50m CPU, 128 to 256 MiB | $0.07 to $0.08 per day | $0.10 per day |
| Sandbox, on Spot | 1 CPU, 4 GiB | $0.02 per hour | $0.02 per hour |
| Runner, on Spot | 0.5 CPU, 1 GiB | $0.01 per hour | $0.01 per hour |
| Proxy, on Spot | 50m CPU, 128 MiB | $0.62 per month | $1 per month |

At rest, the Python app used 79 MiB, the Node app 140 MiB after an install, the runner 150 MiB, and the sandbox 210 MiB.

**Disk quota.** Each Autopilot node takes 100 GB of SSD, and the project's limit is 500 GB per region. The sixth node was refused with a quota error, and pods waited for several minutes. Production and Spot pods use separate nodes, so a few runs at once can reach the limit. Google raised "Persistent Disk SSD (GB)" in `us-central1` to 1,000 GB on the same day. The next limit is eight external addresses per region, which allows about eight nodes.

## D. Gemini API

- **Terms.** They allow this use on the free tier, except that apps offered to people in the European Economic Area, Switzerland, or the United Kingdom must use the paid tier. The API is for professional use and for people aged 18 or over, and the free tier must not receive confidential or personal information. The terms were dated 2026-03-23.
- **Tool calls.** They work with `store: false` when each request repeats the full history, with the model's steps sent back unchanged. A runner in the cluster completed a loop with `gemini-3.6-flash`, and its commands ran in a sandbox. `gemini-3.5-flash-lite` also worked, with canned answers.
- **Limits.** The free tier allows 20 requests per day for `gemini-3.8-flash`. The API stated this limit when it refused a request. One agent run is likely to need more, so the free tier is not usable.
- **Prepaid credit.** The paid tier requires prepaid credit on this billing account. Without any, the API answers 402 with the code `payment_required`. The runner has to end the run on this answer and not wait and retry, because only the owner can fix it.
- **Default model.** On the free tier, `gemini-3.8-flash` returned 503 or timed out until the daily limit was reached. With a paid key, three loops out of three finished, each with two tool calls and canned answers.

## E. Image publishing rules

- Two project repos called the shared workflow by commit SHA. Each one published only its own previews from `changes/*`, and only its own releases from `main`. Any other branch published nothing.
- An older commit of the shared workflow, and a copy of it in the project's own repo, could not sign in.
- A repo deleted and created again under the same name could publish nothing, because its numeric ID differs.
- The job that builds the image could not get an identity token.

Artifact Registry does not support IAM conditions on resource names, so the controller cannot be limited to repositories with a certain prefix. The rule that works is the reverse: Pumphouse's own image repository carries a resource tag, and the controller's role does not apply to anything with that tag. The controller has no permission to change tags. It was refused when it tried to read, delete, or share Pumphouse's images, or to remove the tag.

Any repository added later without the tag is open to the controller, so the Google Cloud project should hold no others.

## F. GitHub rules

`spikes/github/check_f.py` ran against a temporary repo with both rulesets.

- A runner token could not move `main` to an unchecked commit, force push it to a checked one, delete it, merge an unchecked pull request, open a pull request, report a check or commit status, change rulesets, or push a new or edited workflow file.
- The App itself could not force push or delete `main`, or merge a pull request that was unchecked or behind `main`. An organization owner could not merge a checked one.
- A runner token could push a rebased branch that picked up a workflow file added to `main`, so the app does not have to push those branches.
- Not tested: what a runner token can do with a commit that has already passed `pumphouse/ready`. The plan accepts that it could move `main` there, because a person has approved that commit.
- The App could create and delete repos in the organization, which had not been tested before.
