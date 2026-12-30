# Pumphouse: build

Status: approved on 2026-12-29. Source: [spec.md](spec.md).

This is the plan for building Pumphouse: the files it will contain, the order of work, the tests that prove each step, and the risks. It does not repeat the spec. Where a step says "as specified", the linked spec section is the requirement.

## Before starting

The owner publishes this repo before milestone 0, because check E calls a workflow stored in it. It has to stay public, because project repos are public and GitHub lets a public repo call only [reusable workflows stored in a public repo](https://docs.github.com/en/actions/reference/workflows-and-actions/reusing-workflow-configurations). The [shared CI workflow](spec.md#ci-trust) lives here.

There is one installation. Milestone 0 runs in the same Google Cloud project, and nothing tests [installing Pumphouse again](spec.md#non-goals).

The owner creates the installation's Google Cloud project, with billing, and completes the setup by hand in [Creating the app and projects](spec.md#creating-the-app-and-projects). The Gemini key comes from a project with billing, because milestone 0 found the free tier too small.

The "Persistent Disk SSD (GB)" quota in `us-central1` was raised to 1,000 GB after milestone 0, because [each node takes 100 GB](../../milestone-0.md#c-gvisor-everywhere). The next limit is eight external addresses, one for each node.

The owner's machine needs Elixir 1.20, Erlang/OTP 28, Node, Terraform, `kubectl`, [direnv](https://direnv.net), which loads `.envrc`, and `gcloud` with its `gke-gcloud-auth-plugin` component, which `kubectl` uses to sign in to GKE. `.tool-versions` pins the version of everything except direnv, `gcloud`, and its component.

The GitHub App needs these repository permissions: Administration, Contents, Pull requests, Checks, Workflows, and Actions (all read and write), and Metadata (read). It subscribes to push, pull request, workflow run, and repository events.

## Design decisions

These are choices the spec leaves to the build.

| Area | Decision | Reason |
| ---- | -------- | ------ |
| Code layout | One Elixir umbrella with a separate release for each deployed program | One lockfile and one test command, while each image contains only its own code |
| Shared types | A `protocol` app holds the structs and validation for every machine endpoint | The app, runner, and controller cannot disagree about a message without a compile error or a failing test |
| Background work | Oban with its SQLite engine | Closing a change, deleting a project, merging, and sleeping sites must all survive a Spot interruption and be retried |
| Router | Caddy, configured by a file that the controller writes to a ConfigMap | It can answer for sleeping sites by itself, and it needs no Kubernetes credentials. A route change can take about a minute to load. |
| Outbound proxy | Squid 7.8, with the settings that [milestone 0](../../milestone-0.md#a-outbound-proxy) found necessary | Squid can read the TLS hostname without decrypting traffic. See [Risks](#risks). |
| Limiting the controller | Pumphouse's own image repository has a resource tag, and the controller's role does not apply to anything with that tag. The `data` stack creates both. | Artifact Registry does not support IAM conditions on repository names |
| Gemini API | The Interactions API with `store: false` | Google recommends it for new work, and `store: false` stops Google from keeping each conversation for later turns |
| Continuing a run | A new run starts a new conversation that includes the change's recorded history as text, except a review, which always starts over with only its fixed inputs. After an interruption, it starts only when a developer continues it. | No model-specific state has to be saved, and an eviction loses only what was not yet reported. People are watching, so automatic restarts are not worth building. |
| Work leaving the sandbox | Patches only. Bundles are always refused. | Git objects made in the sandbox are never imported, which removes a class of attack |
| Sandboxes | Ordinary gVisor pods that the controller creates, not GKE Agent Sandbox | Agent Sandbox needs its own controller, which would have to be installed, upgraded, and paid for. Pumphouse has no use for its warm pools, pausing, or snapshots, and the isolation is gVisor either way. |
| Kubernetes client | A small module over the Kubernetes API that uses server-side apply | The controller needs few calls, and applying the same template twice is harmless |
| Second limit on the controller | An admission policy in the `platform` stack | Kubernetes roles cannot limit the names of objects that do not exist yet. The policy refuses a change by the controller outside the `runs` namespace, the project namespaces, and the table of routes. |
| Controller identity | The app checks the controller's service account token against the cluster's public signing keys | The app needs no Kubernetes credentials |
| Owner's commands | Mix tasks in a `cli` app, called by the `Makefile`. They reach the internal listener with `kubectl port-forward` and send the token from `gcloud auth print-identity-token`. | The spec asks for Elixir everywhere except the Worker. The app is not under gVisor, which does not support port forwarding. |
| Run tokens | Each token is random. The app stores only its hash, and gives a run's first token to the controller once. If it is lost before the runner uses it, the run counts as interrupted. | Nothing has to be derived again after a restart, and continuing a run takes one click |
| Configuration file | The repo has `installation.example.yaml`. Git ignores the real `installation.yaml`, and the owner keeps a private copy of it. | The file holds no secrets, but it does hold the owner's Google account, which a public repo would publish |
| Pumphouse's own images | Cloud Build, started by `make up` | It needs no container tools on the owner's machine, and always builds for the cluster's processor type |
| Naming a release in the API | `:release` in `PATCH /api/projects/:project/releases/:release` accepts a release number or a full commit SHA | A CI job on `main` knows its commit, but not the release number that Pumphouse assigned |
| Branch names | A change's branch is `changes/<number>`, such as `changes/0042`. The caller workflow runs on pushes to `main` and `changes/*`. The temporary branch for a workflow upgrade is `workflow-upgrade`, which does not match. | The trigger is in each project's caller workflow, where an upgrade can change only the version, so the pattern has to be right from the start |
| Offline setting | A key in Workers KV. Visitors to the app and project sites see the offline page if the key is missing or unreadable. `make up` reads the key first, and stops without changing anything if it says offline or cannot be read. | `make up` cannot bring the app back by accident, and does not need a second way to run with every workload at zero. A change can take a minute or more to reach every location, so `make offline` waits before it stops anything. |

### Protecting `main`

Runner tokens and Pumphouse itself both act as the same GitHub App, so GitHub cannot tell them apart by name. Two separate rulesets on each project repo handle this:

1. **Updates:** only the GitHub App can update `main`. The App is this ruleset's only bypass actor.
2. **Checks:** `pumphouse/ready`, reported by the GitHub App, must pass on an up-to-date branch, and history must be linear. Force pushes to `main` and deleting it are blocked. Nobody can bypass this ruleset, including the App.

A bypass covers every rule in its ruleset, and runner tokens act as the App. The blocks on force pushes and deletion are therefore in the second ruleset.

Runner tokens are limited to one repo and to the Contents permission, so the app itself opens the pull request when a runner reports that its checks passed. Runner tokens have neither the Checks nor the Commit statuses permission, so a stolen token cannot report `pumphouse/ready`, and the second ruleset refuses to move `main` to a commit that has not passed it. Pumphouse treats any push to a change's branch that it did not expect as an ordinary push, which reopens gates.

A runner token can move `main` to a commit that has passed, because GitHub takes it for the App. Pumphouse therefore reports `pumphouse/ready` only when it is about to merge a fully approved commit, and takes the report back if GitHub refuses the merge.

### Data model

All tables are in one SQLite database. History is append-only.

| Tables | Notes |
| ------ | ----- |
| `people`, `invitations`, `sessions`, `sign_in_attempts` | People are keyed by GitHub's numeric ID. Only a hash of each session token is stored. An attempt holds a hash of its `state` until it is used or expires. |
| `projects`, `project_limits` | Holds GitHub's numeric repo ID, the spending limit, and the compute limits |
| `changes`, `change_files` | Numbered per project. `change_files` records whether each file comes from `build.md`, the branch, or both. |
| `gates`, `approvals`, `comments` | Each approval stores the exact commit and the person. Collisions are worked out from `change_files` when a page shows them, so they are not stored. |
| `runs`, `run_events`, `instructions`, `model_costs` | `run_events` feeds the live page. A run stores a hash of each of its tokens, but never a token. |
| `reviews`, `findings`, `ci_results` | Each row belongs to an exact commit |
| `releases`, `release_changes`, `deployments`, `environments` | Environments cover previews, staging, and production, and hold the digest that should run and the wake time |
| `history` | Who did what, when, and to which commit |

Gate changes and release changes each go through one pure function that takes the current state and an event and returns the new state: `Pumphouse.Changes.Gates` and `Pumphouse.Releases.Transitions`. Nothing else may change those states. This lets tests cover every row of the [gate table](spec.md#when-gates-reopen) and the [release table](spec.md#releases) directly.

### Cluster layout

| Namespace | Contains | Inbound from | Outbound to |
| --------- | -------- | ------------ | ----------- |
| `edge` | `cloudflared`, Caddy | Nothing, except `cloudflared` to Caddy | `cloudflared`: Cloudflare and Caddy. Caddy: the app's main listener and project pods. |
| `app` | Phoenix app | Caddy on the main port. Runners and the controller on the internal port. | GitHub, Cloudflare Turnstile, Google APIs |
| `controller` | Cluster controller | Nothing | The app's internal port, the cluster API, Google APIs |
| `runs` | One runner and one sandbox per run | Each sandbox accepts only its own runner | Runners: their own sandbox, the app, Gemini, GitHub, Google APIs. Sandboxes: the proxy only. |
| `egress` | Outbound proxy | Sandboxes and project pods | Approved hosts |
| `p-<project>-preview`, `-staging`, `-production` | Project pods | Caddy | The proxy only |

Every namespace starts with a rule that denies all traffic in both directions. The table lists what is then allowed, along with these:

- **DNS:** Every pod can reach the cluster's DNS, except sandboxes and project pods. The rule names `169.254.20.10`, the address of the cache on each node, because a rule that names the DNS pods does not work on Autopilot. The proxy looks up hostnames for them.
- **Metadata server:** Only the app, the controller, and runners can reach it, because they need it to sign in to Google APIs.
- **Outside hosts:** `cloudflared`, the app, the controller, and runners can reach any public address, but only on the ports they use, so the outside hosts in the table are what they need and not a limit. Private, cluster, and metadata addresses are refused unless the table or this list allows them. The proxy can reach any public address on port 443, and enforces the approved host list itself.
- **Tunnel token:** GKE's Secret Manager add-on mounts the token as a file, using `cloudflared`'s own identity. `cloudflared` therefore needs no access to Google APIs, and Caddy, which has a different identity, cannot read the token.

## Files

```
AGENTS.md                         Conventions for people and agents working on this repo
Makefile                          up, offline, online, destroy
.tool-versions
mix.exs, mix.lock, config/        Umbrella, dependencies, releases
installation.example.yaml         Domain, owner, model, tier, prices, budget alert, approved hosts, accepted workflow version

.github/workflows/
  ci.yml                          CI for this repo
  project-ci.yml                  Shared workflow called by every project

apps/protocol/lib/protocol/       Structs and validation for machine endpoints
  run.ex, run_event.ex, instruction.ex, finding.ex, cost.ex, ci_result.ex, cluster_state.ex, site_size.ex, installation.ex

apps/pumphouse/lib/pumphouse/     The app's business logic
  accounts/                       People, invitations, sessions, GitHub sign-in, Turnstile
  projects/                       Creation, limits, deletion
  changes/                        Changes, gates.ex, branch.ex, checks.ex, failure.ex, merge.ex, close.ex, aids.ex, approvals, comments, collisions
  runs/                           Scheduler, instructions, tokens, budgets, interruptions
  reviews/                        Fresh review, findings, automatic fix pass
  ci/                             GitHub identity tokens, results, failed checks
  releases/                       transitions.ex, deployments, rollback, sleeping
  github/                         KMS signing, tokens, repos, rulesets, webhooks, merging
  cluster/                        What should be running, and what is
  content/                        Markdown, ANSI, Unicode markers
  history.ex, inbox.ex, config.ex, repo.ex
apps/pumphouse/lib/pumphouse_web/
  endpoint.ex, internal_endpoint.ex, router.ex, internal_router.ex
  plugs/                          Worker secret, session, role, origin, rate limit, security headers
  live/                           One LiveView per page in the spec's URL list, with related pages in one file
  controllers/api/                One controller per row in the spec's API table
  access.ex                       The role that each LiveView event needs
  components/                     Theme, gate, diff, log, and finding components
apps/pumphouse/priv/repo/migrations/

apps/runner/lib/runner/
  loop.ex, gemini.ex, tools.ex    Agent loop, model calls, tool definitions
  git.ex, patch.ex, rebase.ex     Clean clone, patch validation, rebasing
  sandbox.ex, api.ex, prompts/    Command server client, app client, fixed prompts

apps/controller/lib/controller/
  reconciler.ex, kube.ex          Compare and apply
  rules.ex                        The last check of every request to the cluster
  templates/                      Run, project, route, and network rule templates
  registry.ex                     Project image repositories and their permissions

apps/command_server/lib/          Runs commands and transfers files inside the sandbox
apps/cli/lib/mix/tasks/           pumphouse.up, .offline, .online, .destroy

worker/                           TypeScript Worker, offline page, tests that run it in Miniflare
images/
  app/, runner/, controller/      Dockerfiles for the Elixir releases
  sandbox/                        Python, Node, command server, dependency_files.yaml
  proxy/                          Proxy configuration
starter/                          Dockerfile, pumphouse.yaml, AGENTS.md, placeholder page, caller workflow
infra/edge/, infra/data/, infra/platform/

acceptance/                       Python scripts with the live tests for the security boxes, and a written walkthrough for each milestone
acceptance/session.py, app.mjs    A temporary session for the live tests, and a browser that uses it
acceptance/probes/                Programs that try to break out of a sandbox, preview, staging, or production pod

docs/milestone-0.md               Results of the platform checks
docs/costs.md                     Measured costs
docs/secrets.md
docs/teardown.md
```

## How the work is done

- Each step below is one pull request, merged by rebase. A step that grows too large is split.
- A step is finished when its own tests pass in CI and the spec boxes it names pass, except those that need the real installation. Boxes are cited by the letter B, then milestone and position in the [spec's checklists](spec.md#milestones), so `B1.8` is the eighth box of milestone 1, and step 1.8 is something else. Each box is listed at the last step it needs within its milestone. If a later milestone adds something the box covers, a step there repeats it.
- Only the 13 boxes that prove the security design get automated tests in `acceptance/` against the real installation: `B1.5`, `B1.6`, `B1.7`, `B1.9`, `B1.13`, `B1.14`, `B1.16`, `B1.18`, `B1.19`, `B1.20`, `B1.21`, `B3.13`, and `B4.10`. Every other box is tested in CI with fakes, or checked in the walkthrough if only a real installation can show it.
- A milestone is finished when its live security tests pass and a person has followed its walkthrough once on the real installation. The walkthrough is a short written procedure in `acceptance/` that uses the milestone's main path from start to finish.
- If the work has to depart from this plan, this file changes in the same commit.
- GitHub, Gemini, Cloud KMS, Turnstile, and Kubernetes are each called from one small module. Tests replace the service with a fake that answers over HTTP, so that they also cover the requests themselves. Ordinary CI uses no cloud account.

## Milestone 0: platform checks

Each check is a small prototype in `spikes/`, run in a temporary cluster in the installation's Google Cloud project. Everything the checks create in Google Cloud has a name that starts with `spike-`, because some names, such as those of identity pools, cannot be reused right after they are deleted. All of it is deleted before milestone 1 starts, so that no test permissions are left behind and the free cluster credit covers the real cluster. Check E's reusable workflow is the exception to `spikes/`. It goes in `.github/workflows/`, the only place GitHub can call it from, and is deleted along with the prototypes. `docs/milestone-0.md` records the result, the date, and the versions used. The spec and this plan are updated before milestone 1 starts if any fallback is needed.

| # | Check | Passes when | If it fails |
| - | ----- | ----------- | ----------- |
| A | Outbound proxy | npm and PyPI installs work with DNS blocked. An unapproved host on an approved host's IP address is refused, and so is a request for an approved host with an unapproved TLS name, a request with no TLS name, and an approved name that leads to a private address. | Try Envoy, then stop and return to the spec |
| B | Sandbox isolation | The full sandbox image runs as an ordinary gVisor pod on Autopilot. Only its own runner can reach it, and only on the command server's port. It can reach nothing but the proxy. The time from request to first command is recorded on Spot, with and without a ready node. | Return to the spec. If only the start time is a problem, decide with the owner whether the wait is acceptable. |
| C | gVisor everywhere | The starter project, a Python web app, and a runner work under gVisor on Autopilot. The runner can read its one secret from Secret Manager. The projects install packages through the outbound proxy, and their pods stay within the spec's [cost estimates](spec.md#expected-monthly-cost). | Return to the spec |
| D | Gemini API | A scripted agent loop makes tool calls through the Interactions API with `store: false`, and the free tier's terms allow this use | If the terms do not allow it, use the paid tier. If tool calls do not work with `store: false`, use the older `generateContent` API. |
| E | Image publishing rules | A repo can publish only its own previews from a branch and its own releases from `main`. The wrong repo, workflow version, or branch is refused. The controller cannot touch other image repositories. | Return to the spec |
| F | GitHub rules | Both rulesets in [Protecting `main`](#protecting-main) behave as described. A runner token cannot move `main` to a commit that has not passed `pumphouse/ready`, force push `main` even to a commit that has passed, delete `main`, merge a pull request whose check has not passed, report a check, or push a new workflow file. It can push a rebased branch that picks up a workflow file already on `main`. | If only the push of a rebased branch fails, the app pushes those branches. If a runner token can do anything it should not, stop and return to the spec. |

All of them except D decide whether the security design holds, so D goes last. Box: `B0.1`.

## Milestone 1: thin slice

Steps 1.1 and 1.2 come first. After that, three tracks can go ahead at the same time: the app (1.3 to 1.7), infrastructure (1.8 to 1.11), and agents (1.12 to 1.14). They meet in 1.15.

The tracks depend on each other in these places:

- Steps 1.8 and 1.9 need an app that can start, report its health, and hold a LiveView connection open, which 1.4 provides. Until it is merged, they use a small stand-in.
- Step 1.8 needs Caddy and `cloudflared`, which 1.9 deploys. Until then, it runs both on the owner's machine.
- The controller and runner call endpoints that 1.7 provides. Until it is merged, they are tested against a fake app built from the messages in 1.2.
- Step 1.6 pushes the starter files that 1.14 creates, and signs with a KMS key that 1.9 creates in the `data` stack. Until those are merged, it is tested with stand-in files and a KMS key imported by hand, under a name that the `data` stack does not use.
- Creating a project in 1.6 waits for the controller to prepare the project's image repositories, which it can do from 1.15 on. Until then, 1.6 is tested against a fake controller.
- Step 1.11 uses stand-in pods for any sandbox, runner, or project pod that does not exist yet. Step 1.20 tests the real ones.
- Step 1.12 tests package installs through the proxy, which 1.11 builds. Until that is merged, it uses the prototype from milestone 0.
- Step 1.14 adds the app's endpoint for CI results to the main listener, which 1.4 provides.
- Step 1.19 needs `make up` from 1.9 and the controller from 1.10.

Three platform assumptions are tested as the first task of the step that depends on them, before the rest of it is written: the wildcard hostname and live connections in 1.8, and KMS signing in 1.6.

| Step | Work | Tests that prove it | Boxes |
| ---- | ---- | ------------------- | ----- |
| 1.1 Skeleton | Umbrella, releases, `AGENTS.md`, and `ci.yml`, which checks formatting, compiles with warnings as errors, and runs all tests, the Worker's tests, and `terraform validate` | CI passes on the empty skeleton | |
| 1.2 Protocol | Every machine message as a struct, with validation where data enters | Each message survives a round trip. Unknown fields, wrong types, and oversized values are refused. | |
| 1.3 Core data | Migrations, projects, changes, numbering, history, and the complete gate function | Every row of the gate table, plus combined events. Two people creating changes at once never share a number. | |
| 1.4 Sessions | Both listeners, the health check that `make up` calls, the check of the owner's Google identity on the internal listener, Turnstile, GitHub sign-in with PKCE and `state`, the owner and viewer roles, security headers, origin checks, rate limits, and the theme | A test walks every route in both routers and fails if one lacks a session or machine identity check, or if a viewer can open the invitations, settings, or inbox pages, which later steps add. Every LiveView event and state-changing API request is sent as a viewer and refused, and an event that the test does not cover fails it. Replayed, missing, and mismatched `state` values are refused. The internal listener refuses a Google identity token from any account but the owner's. The database and logs never contain a GitHub token. | `B1.1`, `B1.12` |
| 1.5 Untrusted content | Markdown, diffs, terminal output, and Unicode markers, as in [Displaying untrusted content](spec.md#displaying-untrusted-content) | A set of hostile samples is rendered in a real browser. No script runs, and hidden text is visible. | `B1.10` |
| 1.6 GitHub | KMS signing, runner tokens, repo creation, secret scanning, push protection, rulesets, and webhooks. GitHub does not resend webhooks that the app missed, so each time the app starts, it reads the branch, pull request, and CI status of every open change, and handles any difference as if the webhook had arrived. Creating a project follows a fixed order: create the repo, wait for the controller to report that the project's image repositories and permission to publish are ready, push the starter files, then add the rulesets. Pushing earlier would start CI before it can publish, and the rulesets would block a later push. | First, GitHub accepts an App token request signed with the imported key. If it does not, the key is kept in Secret Manager, readable only by the app. Then recorded responses from GitHub, plus a live test against a temporary repo, which must have secret scanning and push protection on. The starter files are not pushed until the controller reports that it is ready. The App is refused when it tries to change this repo, and a project cannot be named `pumphouse`. Issue, comment, and review events are dropped on arrival. Against a fake GitHub, the app starts after missing a push, a closed pull request, and a finished CI run, and catches up. | `B1.13`, `B1.15` |
| 1.7 Runs and cluster state | The app's side of the runner and controller: endpoints for runs, run tokens, GitHub tokens, costs, and cluster state, and a scheduler that starts and ends runs. The spending check before every model call uses the default limit, and a run ends when its project reaches it. | A run token is refused for another run, after it expires, and after its run ends. The controller cannot get a run's first token twice, and a run whose token is never used becomes interrupted. A controller identity token that is forged or meant for another service is refused. With the limit reached, the next model call is refused. | `B1.17` |
| 1.8 Edge | The Worker, which removes any incoming copy of its secret header, adds the secret only for the app's hostname, redirects the bare domain to `www` even while offline, serves the offline page, and marks every page `no-transform` so that Cloudflare does not add its analytics script. The `www` site itself is [separate](spec.md#marketing-site). Also the `edge` stack. | First, a wildcard hostname on the free plan reaches the right service through the Worker, and a LiveView connection stays open for an hour and reconnects after the app restarts. If the wildcard fails, each project gets a DNS record. If the connection fails, return to the spec. Then Worker tests for each hostname type, a forged header, and an unreadable offline setting. Cloudflare's API reports that the Worker's routes fail closed. If the Terraform provider cannot set this, `make up` sets it through the API. | |
| 1.9 `make up` | Reads the offline key before anything else. If the key says offline or cannot be read, it stops and changes nothing. If the key has never been set, or its Workers KV namespace does not exist yet, this is a new installation. Then it creates the state bucket, `edge`, `data`, and `platform`, in that order, so that teardown is the exact reverse. `platform` includes Caddy and `cloudflared`. It is applied in two passes, the cluster first, because Terraform cannot plan the custom resource that mounts the tunnel token until the cluster exists. The cluster's own deletion protection is turned off in Terraform, because everything that must outlive it is in `data`. Asks for missing secrets and sends them straight to their stores. Builds images. Sets up a Google Cloud budget alert. Waits for a healthy app, and then sets the key of a new installation to online. | The first run ends with a healthy app. Running it again with the same configuration changes nothing. With the key set to offline, or unreadable, nothing changes. | `B1.24` |
| 1.10 Controller | Reads what should be running, applies fixed templates, and reports health. Creates the sandbox first, then its runner with the sandbox's address and run token. Neither pod restarts by itself. Deletes a sandbox when its runner has ended or its run is no longer active, even if the app cannot be reached. | Requests outside the templates are refused. Applying the same state twice changes nothing. No sandbox is left behind after its runner is evicted, with the app running or stopped. Its Kubernetes role is compared with a fixed list. In Google Cloud, it is refused when it tries to read, delete, or share Pumphouse's own images, or to remove the tag that protects them. | `B1.18` |
| 1.11 Proxy and network rules | The proxy chosen in milestone 0, its approved host list, and every rule in [Cluster layout](#cluster-layout) | Check A, repeated against the real cluster. Each of Pumphouse's own pods reaches what it needs and is refused private addresses and other ports. The app, controller, and a runner can sign in to Google APIs, and `cloudflared` gets its token from the mounted file. If the token cannot be mounted, `cloudflared` reads it from Secret Manager. | |
| 1.12 Sandbox | The command server and the sandbox image. The image and project pods set the standard proxy variables, and `NODE_USE_ENV_PROXY=1`, because Node's own `fetch` otherwise ignores them. | Large output, timeouts, killed commands, and file transfers. npm and pip installs work through the proxy. | |
| 1.13 Runner | The agent loop, tools, the spending check before each model call, waiting out Gemini's rate limits for up to five minutes, cost reports, clean clone, patch validation, and pushing | Validation inspects the resulting Git tree, not only the patch text. Hostile patches cover each rejection in [Agent runs](spec.md#agent-runs). A bundle is refused. Planted hooks and configuration never run. When the app refuses the spending check, the runner makes no model call and ends. Against a fake Gemini, a short rate limit does not end the run, and one longer than five minutes ends it as interrupted. | `B1.8` |
| 1.14 Project CI | The starter project, `project-ci.yml`, and the app's endpoint for CI results. CI runs on every push to `main`, so the app records a valid report for a commit that has no release, but does not act on it. That covers every commit on `main` before step 4.2. From step 4.2 on, it covers workflow upgrade commits, and merges whose release has not been created yet. If the app cannot be reached, the reporting job keeps trying for up to five minutes, then fails. The caller file grants the identity token permission, and every job that touches project code gives it up. CI starts the image as the same non-root user, with the same dropped privileges, as the cluster does, and waits for its health check to pass. | A hostile project tries to get an identity token from each command, a test, and its `Dockerfile`. A missing or changed lockfile fails. Results from the wrong repo, commit, or workflow version are refused. A valid report for a commit with no release is recorded and changes nothing else, and the CI job passes. The reporting job is run against a fake app that is down briefly, and one that stays down. | `B1.19`, `B1.22` |
| 1.15 Previews | Project namespaces, quotas, image repositories, routes, and preview deployments by digest | A preview appears for a pull request. When the pull request closes, the preview disappears and its images are deleted. The first CI run of a new project can publish its image. | `B1.5`, `B1.9`, `B1.11`, `B1.14`, `B1.20`, `B1.21` |
| 1.16 Workflow upgrade | Moving every project to a new version of `project-ci.yml`, as in [Emergency workflow upgrade](spec.md#emergency-workflow-upgrade). `make up` applies the new version to Pumphouse and Google Cloud. The App creates the commit on a temporary branch and reports `pumphouse/ready` on it, then moves `main` to it. | Two projects move to a new version, and results and images from the old one are refused. GitHub fails partway through, and the upgrade finishes once it returns. The commit changes only the version. | |
| 1.17 Deleting a project | The four steps in [Deleting a project](spec.md#deleting-a-project), as retried jobs, in the app and through `make destroy` | One step fails and is retried until deletion finishes. Another project is unaffected. The name can be used again, and the new project refuses CI results from the deleted repo. `make destroy` changes nothing if the app does not respond. | `B1.25`, `B1.26` |
| 1.18 Stage flow | The path from a new change through Intent, Spec, and Build to a pull request and preview, with its pages. The runner's allowed paths depend on the stage. Before the Build gate is approved, they are the change's stage files up to and including the current stage. After it, they are all three stage files and code. Editing an approved stage file reopens its gate and the later ones, and if that includes the Build gate, code is off limits again until it is approved, except to resolve conflicts. A button on the change's page continues an interrupted run from the last pushed commit. The pages where people write and approve remind them that intents, specs, and builds are public, that anyone can open previews and staging sites, and that viewers can see comments and run history. | A full run against a fake Gemini that tries to edit code early and is refused. An edit to an approved `spec.md` during the Build stage is accepted and reopens the Spec gate. Against fakes, an interrupted run is continued from the change's page. | `B1.4` |
| 1.19 Offline switch | `make offline` and `make online`, including `FORCE=1`. Offline works without a responding app. Once runs have stopped or the two minutes are up, it stops the controller before it scales down anything else, so that the controller cannot bring sites back. Once the controller has stopped, it deletes every pod left in `runs`, because scaling to zero does not remove them and only the controller would otherwise delete them. | Against fakes: a healthy app, a stopped app, and an active run with each. No pod is left in `runs`. `make online` keeps the page up while the app is unhealthy, and `FORCE=1` removes it. No project site comes back while the installation is offline. | `B1.23` |
| 1.20 Acceptance | Probes for the sandbox and previews, two sample projects, and cost measurements in `docs/costs.md` | The live security tests. The App cannot create a fork, so the walkthrough covers the pull request from a real one. The walkthrough takes one change in each sample project from intent to a preview, takes the installation offline and back, and deletes a project. A day of idle billing data projects to less than $25 per month, with one project whose preview is awake to stand in for its production site. The total includes node IP addresses or NAT, and network traffic, which the spec's table leaves out. If it is too high, revisit pod sizes, then return to the spec. | `B1.2`, `B1.3`, `B1.6`, `B1.7`, `B1.16` |

Milestone 1 has no fresh review and cannot merge changes. Projects made before step 4.2 have no releases. Their first merge after it creates one, which contains a change and so waits for approval like any later release. Projects are kept, and not created again, because the idle day in step 4.6 measures them.

The workflow upgrade (1.16) comes earlier than the spec's milestones need it. Each project's workflow file names one version of `project-ci.yml`, and only an upgrade can change it. Without this step, any later change to `project-ci.yml` would strand the projects that already exist. While Pumphouse is being built, every such change is rolled out this way. Until step 3.1 adds rebasing, a change that is open during an upgrade cannot pick up the new version, so its work moves to a new change.

The spending limit applies from the first model call, but it stays at the default until step 2.6 lets the owner change it.

## Milestone 2: team

| Step | Work | Tests that prove it | Boxes |
| ---- | ---- | ------------------- | ----- |
| 2.1 People | Invitations stored by numeric ID, the developer role, and closing open connections when access ends. | The viewer test from 1.4 is repeated for a GitHub user who was never invited and for one whose invitation was revoked. A renamed account gains nothing. | `B2.3`, `B2.4`, `B2.5`, `B2.6` |
| 2.2 Shared runs | Live updates, ordered instructions, stopping, and one active run per change, enforced by a unique index in the database | Two browsers watch and instruct one run. Simultaneous starts produce one run. | `B2.1`, `B2.2` |
| 2.3 Gates and inbox | Comments on a change, rejection with a comment, approval of an exact commit, simultaneous actions, and the inbox | The branch moves between loading the page and approving. Two people approve at once. An ordinary comment is recorded in the history and changes no gate. | `B2.7`, `B2.9`, `B2.10` |
| 2.4 Collisions | Comparing file lists when a `build.md` is written and after each push | Listed and unlisted files | `B2.8` |
| 2.5 Interrupted runs | Ending runs that must wait, and showing them and interrupted runs in the inbox, with the button from step 1.18 to continue them | Against fakes, with the clock moved forward: an eviction, and an app outage of more than five minutes. Nothing restarts by itself, and a continued run does not rebase. | `B2.12`, `B2.13`, `B2.15` |
| 2.6 Limits | Settings for the spending limit, the number of active runs, and the CPU and memory of a project's sites, and the run queue. A site's size is one of four, each with a ratio of memory to CPU that Autopilot runs without changing it. The owner cannot set a replica limit until step 4.2, because only production can have more than one. When a size changes, the namespace quota stays at its largest until the old pods are gone, because a smaller one could leave no room for their replacements. | Several runs reach the limit together and overshoot by no more than the calls in progress. Raising the limit and a new month each let a developer continue the runs that it ended. A queued run starts when another ends. A new size reaches the pods, and the quota shrinks only after the old ones are gone. | `B2.11`, `B2.14` |

## Milestone 3: review

| Step | Work | Tests that prove it | Boxes |
| ---- | ---- | ------------------- | ----- |
| 3.1 Rebasing | Rebase at the start of a stage and on approval, conflict runs, and gate events. A rebase that needs no agent runs without a sandbox. | Real Git repos covering clean, touching, and conflicting rebases. A push the runner has not seen is never overwritten. Rebases and conflict fixes start while the project is at its run limit. Box `B2.13` is repeated, now that a continued run could rebase by mistake. | `B3.9`, `B3.10`, `B3.14`, `B3.18` |
| 3.2 Fresh review | Review runs with a fixed prompt and only the inputs the spec lists | The test compares the exact request sent to Gemini with the allowed inputs, so nothing from the build run can leak in | |
| 3.3 Fix pass | One automatic fix pass, later findings shown but not blocking, and the Test gate | Reviews with findings, without findings, that fail, and that run out of budget | `B3.2`, `B3.3`, `B3.4` |
| 3.4 Failed checks and waiting instructions | Failed checks in the inbox with a "Send to agent" button, holding instructions sent during a review for the next build run, and rerunning a job. A CI run that ends without reporting a result counts as failed. | A failure starts nothing by itself. A CI run that ended without reporting appears in the inbox. An error sent to the agent and an instruction, both during a review, reach the same build run. A failure on an old commit is dropped. | `B3.15`, `B3.17` |
| 3.5 Merging | The pull request gate, `pumphouse/ready`, one merge at a time, and the major finding rule. The merge call names the approved commit. | Merges attempted with each condition missing, including with a runner token, and by another account. Box `B2.9` is repeated for the Test and pull request gates. | `B3.1`, `B3.5`, `B3.8`, `B3.11`, `B3.12`, `B3.13` |
| 3.6 Review aids | Files outside the plan, and highlighted dependency and configuration files | Both languages, renamed files, and files in subfolders. The reviewing agent's input does not say which files are outside the plan. | `B3.6`, `B3.7` |
| 3.7 Closing | The four steps in [Closing a change](spec.md#closing-a-change), as retried jobs | Each step fails once and is retried. Closing during a merge is refused. Collision warnings from step 2.4 clear when a change closes. | `B3.16` |

Approved changes merge in the order in which their pull requests were approved. A change that only waits for its own rebase or checks holds up the ones after it, because each merge would send it back to be rebased again. One that needs a person does not. When GitHub refuses a merge, the change's page says why, and Pumphouse tries again every minute.

GitHub's rebase merge always writes new commits, so the commit on `main` differs from the approved one. Pumphouse records both, and uses the commit from GitHub's merge response for the release.

## Milestone 4: releases

| Step | Work | Tests that prove it | Boxes |
| ---- | ---- | ------------------- | ----- |
| 4.1 Release states | The transition function, change lists, and numbering | Every allowed transition, and a refusal of every other pair of states | |
| 4.2 Deployments | Staging on merge, production by digest, first releases, and retries. The owner can set a project's replica limit next to the limits from step 2.6. If the app stops after GitHub merges a change but before the release is created, the retried job finds the merge and creates it. A new release uses a CI result that was already recorded for its commit. When the app starts, it also checks the CI of any release that is still building. A project made in an earlier milestone gets its first release from its next merge. Deleting a project, from step 1.17, now also covers its releases, staging and production sites, and release images. | Failures at the build, staging, and production steps. Against fakes: the app stops between a merge and its release, and CI reports before the release exists. CI for a release ends while the app is down, without reporting, and the release becomes Failed. The production digest always equals the staging digest. Deleting a project with a live release leaves nothing behind. | `B4.1`, `B4.2` |
| 4.3 Approval and rollback | Approving a release with its list, one production deployment at a time, and rollback | A merge in the middle of a production deployment. Rolling back twice. A rollback that fails. After `make offline` and `make online`, sites run the same images and rollback still works, an unhealthy production site keeps the page up, and an unfinished build or deployment counts as failed and can be tried again. Box `B2.9` is repeated for the release gate. | `B4.3`, `B4.4`, `B4.5`, `B4.6`, `B4.7`, `B4.8` |
| 4.4 Sleeping | Sleep 24 hours after the last deployment or wake, the asleep page, and wake buttons | The clock is moved forward in tests. Constant visits do not delay sleep. A viewer cannot wake a site. | `B4.9` |
| 4.5 Upgrades and releases | How the upgrade from step 1.16 affects releases. Its commit creates no release, releases that are already built can still be deployed or rolled back to, and one whose build failed or was still running cannot be rebuilt. | An open change, a waiting release, and a failed release all cross an upgrade. CI on the upgrade commit creates no release. | `B4.11` |
| 4.6 Finish | One pass over the remaining work: `docs/secrets.md`, with the exact commands to replace each secret, and `docs/teardown.md`, with the exact commands to remove the installation, including how to remove the database disk's protection before destroying the `data` stack. An automated accessibility scan, and probes in staging and production. | The scan runs in CI on the project, change, run, release, and inbox pages. The probes pass. A day of idle billing data is recorded with every project but one deleted. The guides are reviewed like code. | `B4.10`, `B4.12`, `B4.13` |

Each deployment to staging or production is a row that says what started it, who, and which changes it contained. Those rows are also the record of approvals for releases, so there is no separate one. A partial unique index allows one running deployment for each project and environment. The controller labels a site's pods with the deployment's number, so trying the same image again starts new pods, and a late report about an earlier attempt is ignored.

A release whose production deployment fails waits for approval again, so approving it again is how it is retried. The app looks for sites whose day is up every few seconds, together with the queue of runs, and not with a scheduled job for each site.

## Risks

1. **The outbound proxy may not work as specified.** It has to check both the requested host and the TLS hostname. Squid 7.8 passed check A, but no page for `ssl_bump`, which this relies on, was found in the documentation for version 8. The version is pinned.
2. **A runner holds a real GitHub token.** Its protection is the two rulesets, the narrow token, and one-hour expiry. Check F must pass before the design is relied on.
3. **Autopilot can be slow to add a node.** In milestone 0, a run's first command took over two minutes when it needed a new node, and longer when a quota was reached. The run page shows what it is waiting for, so that this does not look like a failure.
4. **SQLite allows one writer.** Live run output is the heaviest load. The app writes it in batches.
5. **The first database loss is final.** There are no backups, by design. The disk is protected from deletion in Terraform, so a full teardown has to remove that protection first.
6. **Typed Elixir finds only some mistakes.** The compiler checks what it can infer. Tests carry the rest, especially for struct fields and messages between processes.
7. **Gemini's limits and prices can change.** The model, tier, and prices are configuration, not code.
8. **Two guides are mostly untested.** `docs/secrets.md` and `docs/teardown.md` are first followed when they are needed, which may be after a leak. Their Terraform commands have been run as plans, and their commands that only read have been run, but nothing has been replaced or removed with them. A mistake in the teardown guide could leave something running that still costs money, so it ends with commands that list what is left.
9. **GKE can displace the tunnel or the router.** Its own pods outrank every other pod. On 2026-12-29, one of them took the tunnel's place shortly after `make online`, and every site answered 530 for 100 seconds while a new node started. A second copy of each pod, on another node, would prevent this for about $8 more per month. The spec does not ask for high availability, so there is one of each.

## Sources checked

These were read on 2026-12-28 and 2026-12-29. Anything about a platform that is not listed here is an assumption for milestone 0 or 1 to test.

- [The AI-native SDLC playbook](https://claude.com/resources/articles/the-ai-native-sdlc-playbook), whose `plan.md` is this file's model
- [GitHub: reusable workflows](https://docs.github.com/en/actions/reference/workflows-and-actions/reusing-workflow-configurations) and [identity tokens](https://docs.github.com/en/actions/reference/security/oidc)
- [Running pods under gVisor on GKE](https://docs.cloud.google.com/kubernetes-engine/docs/how-to/sandbox-pods) and [its limits](https://docs.cloud.google.com/kubernetes-engine/docs/concepts/sandbox-pods)
- [Installing GKE Agent Sandbox](https://docs.cloud.google.com/kubernetes-engine/docs/how-to/how-install-agent-sandbox), which this plan does not use, and [its guide](https://docs.cloud.google.com/kubernetes-engine/docs/how-to/agent-sandbox), which gives the node start times
- The [Secret Manager add-on](https://docs.cloud.google.com/secret-manager/docs/secret-manager-managed-csi-component)
- [`cloudflared` run parameters](https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/configure-tunnels/run-parameters/), for reading the tunnel token from a file
- [Gemini Interactions API](https://aistudio.google.com/docs/interactions-overview), which does not say whether tool calls work with `store: false`, so check D tests it
- [Gemini function calling](https://aistudio.google.com/docs/function-calling)
- [Elixir compatibility](https://hexdocs.pm/elixir/compatibility-and-deprecations.html)
- [Squid `ssl_bump`](https://www.squid-cache.org/Doc/config/ssl_bump/)
