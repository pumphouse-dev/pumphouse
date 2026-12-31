# Pumphouse: spec

Status: approved on 2026-12-29. Prices and plan limits were checked on 2026-12-23, and Gemini prices on 2026-12-28.

## Summary

Pumphouse is a web app where several developers steer Gemini agents through a shared software project. Work moves through stages adapted from the [AI-native SDLC playbook](https://claude.com/resources/articles/the-ai-native-sdlc-playbook). [Non-goals](#non-goals) lists the parts of the playbook that are left out. The Intent, Spec, and Build stages each commit a file to the project's Git repo. A person approves each stage before the next one starts.

This spec covers two things:

- **The app:** this repo, which is public. It contains the web app, API, agent runner, infrastructure code, and starter project.
- **Projects:** any number of specific software projects created from the app. Each has its own GitHub repo and is a web service in a container, written in a language the [sandbox image](#agent-runs) supports.

## Goals

- Developers do everything in a browser, with no local setup.
- Several developers can work on one project without colliding.
- Anyone who passes a captcha can view the app. Only the owner and invited people who sign in can act in it.
- Every change is tested, previewed, and promoted through staging to production.
- One command takes the app and every project offline, and their URLs then show a static page.
- An idle installation costs less than $25 per month with one project.
- The owner can delete a project, including its GitHub repo and everything Pumphouse runs or stores for it.

## Non-goals

- Open sign-up, billing, or hosting for paying customers.
- High availability. Spot interruptions are acceptable.
- Repeatable installation. There is one installation, and nothing tests installing Pumphouse again from nothing.
- A full browser IDE. Developers read diffs and direct agents, and only agents edit files.
- Managed databases, secrets, and persistent storage for projects in the first version. Files a project's container writes are lost when it restarts.
- Database backups.
- Archiving or renaming projects.
- Changing the owner of an existing installation.
- The [marketing site](#marketing-site), which has its own repo.
- Projects that are not web services, such as mobile apps, desktop apps, command-line tools, and libraries.
- Projects that need more than one container image.
- Sandbox images defined by a project, and languages other than Python and TypeScript, in the first version.
- Model providers other than Gemini.
- Routine upgrades of the [shared CI workflow](#ci-trust) of an existing installation, in the first version. There is an [emergency upgrade](#emergency-workflow-upgrade) for security fixes.
- The playbook's Maintain stage, in the first version. Projects have no monitoring, so nothing could detect a problem and start a change.
- The playbook's evals for agents, in the first version. They need a set of past changes to measure against, and a new installation has none.
- The playbook's named release manager, in the first version. Teams are expected to be small, so any developer can approve a release.

## Roles

| Role      | Can do                                                                                                | Access                                                          |
| --------- | ----------------------------------------------------------------------------------------------------- | --------------------------------------------------------------- |
| Owner     | Do everything a developer can, manage invitations, projects, and budgets, and run the `make` commands | GitHub sign-in with the account named in the configuration file |
| Developer | Create and close changes, direct runs, comment, and approve gates                                     | GitHub sign-in with an invitation                               |
| Viewer    | View projects without changing anything                                                               | Cloudflare Turnstile only                                       |

- Each installation has one owner, who also runs it. The owner needs no invitation.
- Only the owner can invite people. An invitation makes someone a developer on every project.
- People are identified by GitHub's numeric user ID, because a username can be changed and then claimed by someone else. The configuration file names the owner by that ID. The owner invites people by username, and the app looks up the ID and stores it with the invitation.
- Viewers can see projects, changes, stage files, comments, approvals, runs, releases, environments, and project history.
- Viewers cannot see invitations, settings, or the approval inbox.
- Viewers cannot cause spending. Their visits do not wake a [sleeping](#sleeping-sites) preview or staging site, or keep one running.

## Workflow

The unit of work is a **change**. Its files live in the project repo under `changes/<number>/`, such as `changes/0042/`.

Pumphouse assigns the number when the change is created. Numbers start at `0001` in each project, are zero-padded to four digits so they sort in file listings, and are never reused. The same padded number identifies the change in URLs and API paths. It is unrelated to GitHub issue and pull request numbers.

| Stage  | Agent produces                        | Gate                                                               |
| ------ | ------------------------------------- | ------------------------------------------------------------------ |
| Intent | `intent.md`                           | A developer accepts the intent                                     |
| Spec   | `spec.md`, with concerns flagged      | A developer approves the spec                                      |
| Build  | `build.md`, then code on a branch     | A developer approves `build.md` before any code is edited          |
| Test   | Test results, review fixes, a preview | A developer checks the preview after review is complete            |
| Deploy | A merged pull request, then a release | A developer approves the pull request, then the production release |

Rules:

- Gates are named after their stage. Deploy has two: the pull request gate, which belongs to the change, and the release gate, which belongs to a [release](#releases) and can cover several changes.
- Rejecting one of a change's gates requires a comment, which goes back to the agent as its next instruction.
- Editing an approved file, pushing code, or rebasing can reopen gates, as listed in [When gates reopen](#when-gates-reopen).
- A change's files and gates are final once it merges or is [closed](#closing-a-change). Any further work is a new change.
- Any one developer, or the owner, can approve any gate, release, or rollback, including for work they started or directed.
- The pull request gate lists every file the change touches that its approved `build.md` does not, so the approver can see where the code went beyond the plan. The reviewing agent is not told about these files.
- Gates count only when approved in Pumphouse. A GitHub comment or review does not satisfy a gate.
- An approval of a change's gate names the exact commit that the approver's page showed. The server compares it with the branch's latest commit on GitHub, before any rebase that the approval itself triggers. If they differ, the approval is refused and the page shows the new version. The project's history records the approved commit.

Each project repo has an `AGENTS.md` with its conventions and known mistakes. Changes to that file are reviewed like code.

### When gates reopen

This table is the only definition of which approvals survive an event. It covers the gates that belong to a change, and a reopened gate must be approved again.

| Event                                                     | Approvals kept            | Gates reopened                |
| --------------------------------------------------------- | ------------------------- | ----------------------------- |
| `intent.md` is edited                                     | None                      | Intent and all later gates    |
| `spec.md` is edited                                       | Intent                    | Spec and all later gates      |
| `build.md` is edited                                      | Intent, Spec              | Build, Test, and pull request |
| Any other push to the branch                              | Intent, Spec, Build       | Test and pull request         |
| Clean rebase, and `main` did not touch the change's files | All                       | None                          |
| Clean rebase, and `main` touched the change's files       | Intent, Spec              | Build, Test, and pull request |
| Rebase with conflicts, once they are resolved             | Intent, Spec              | Build, Test, and pull request |
| A review after a clean rebase reports a major finding     | Intent, Spec, Build, Test | Pull request                  |

- A **change's files** are the files listed in its `build.md` plus every file its branch actually changes compared with `main`.
- Only gates that were already approved can reopen. A kept approval never approves a gate that was still waiting.
- If one event matches several rows, the row that reopens the earliest gate applies.
- Every event in the table except a review finding produces a new commit, so tests, the preview, and review must finish again before the change can merge, even when all approvals are kept.
- If those checks lead to a fix after a clean rebase, the fix is an ordinary push and reopens the Test and pull request gates.

### Keeping branches up to date

Pumphouse keeps each change's branch current with `main`. This is fixed app logic, not an instruction to the agent.

- At the start of each stage, the runner rebases the branch onto the latest `main` and records which `main` commit it used. A new run that continues the same stage, such as after a Build approval or an interruption, does not rebase.
- The runner pushes a rebased branch with `--force-with-lease`, so it cannot overwrite commits it has not seen.
- A branch is never rebased while an agent is working on it. The next stage picks up any newer commits.
- If the rebase has conflicts, the stage does not start. The agent resolves them as a separate task, and any resulting code goes through tests and review again. If the agent cannot resolve them, it asks for a person in the approval inbox.
- [When gates reopen](#when-gates-reopen) defines which approvals a rebase keeps.
- When a rebase reopens the Build gate, code already on the branch is kept. The agent checks `build.md` against the new `main` and updates it if needed, and a developer approves it again. Until then, the agent edits no code except to resolve conflicts. After approval, it changes only the code affected by changes to the plan, and tests and review run again.
- When someone approves the Build, Test, or pull request gate, the server first checks that the branch contains the latest `main`. If it does not, the runner rebases it before the approval can count:
  - **Build:** If the rebase is clean and `main` did not touch the change's files, the approval is accepted. Otherwise, the agent updates `build.md` if needed, and a developer must approve it again.
  - **Test and pull request:** The tests, preview, and review must finish again before anyone can approve.

### Fresh review

Every pull request is reviewed by an agent that has not seen how the code was written. The **build run** writes the code, and a separate **review run** reviews it.

- The app starts a review run when a pull request opens and after every push to it, once the run that pushed has finished. The build run cannot start, skip, or configure a review.
- Each review run starts a new Gemini conversation with a fixed prompt. It receives the diff, a read-only checkout, the approved `intent.md` and `spec.md`, and `AGENTS.md` from `main`. It is not given the build run's conversation or summary.
- The review is non-interactive. Findings are ranked by severity (major, moderate, minor).
- Each pull request gets one **automatic fix pass**. The first review that has findings sends all of them to a new build run as one batch. The build run fixes them and pushes once, which starts the next review.
- Findings from later reviews are shown to the approver, most severe first. They do not block the change. A developer can have the agent fix them by instructing it or by rejecting the gate.
- A result applies only to the exact commit that was reviewed. A new commit needs a new review.
- The Test and pull request gates stay closed until the latest commit has a completed review and any automatic fix pass has finished. A review that fails or runs out of budget does not count as completed.
- If a review or the automatic fix pass fails or runs out of budget, the change appears in the approval inbox.
- Review runs count toward the project's monthly spending limit.

### Closing a change

Any developer, or the owner, can close a change that has not merged, and must confirm it. A closed change cannot be reopened.

1. Pumphouse stops the change's run and removes the change from the approval inbox and collision warnings.
2. The GitHub App closes the pull request, if there is one. The branch is kept, so the change's files can still be read.
3. The cluster controller removes the preview and its image.
4. Pumphouse marks the change as closed. Its page, comments, approvals, runs, and reviews can still be viewed, and the project's history records who closed it and when.

- A change cannot be closed while it is being merged.
- If a step fails, the change is shown as being closed and Pumphouse retries until it succeeds.

## Project contract

Pumphouse does not assume a framework, and only the [sandbox image](#agent-runs) limits the choice of language. Every project repo must provide:

| File             | Purpose                                                                    |
| ---------------- | -------------------------------------------------------------------------- |
| `Dockerfile`     | Builds one image that serves HTTP on `$PORT`                               |
| `pumphouse.yaml` | Names the setup, lint, test, and build commands, and the health check path |
| `AGENTS.md`      | Records conventions and known mistakes for agents                          |

- The sandbox and CI both run the commands in `pumphouse.yaml`.
- A project that has dependencies must commit a lockfile, and its setup command must install exactly what the lockfile lists. CI fails if a dependency manifest has no lockfile, or if the setup command changes the lockfile. The `Dockerfile` must install the same way, which the [fresh review](#fresh-review) checks.
- A new repo holds a starter project: a static placeholder page that meets the contract, so its first deployments work before a stack is chosen.
- In a project's first change, the agent proposes a stack in `spec.md` that the sandbox image supports. Approving the spec approves the stack, and the build replaces the placeholder.
- CPU, memory, and replica limits are set in Pumphouse by the owner. A repo cannot raise its own limits.

## Working together

- **Shared runs.** Nobody owns a run. Any developer, or the owner, can watch it live, instruct it, stop it, start the next one, or act on the change's gates at any time. Instructions reach the agent in the order the server receives them, each labeled with its author.
- **One run at a time.** Only one run may work on a change at a time, whatever its type. An instruction sent when no run is active starts one, as soon as the limits allow. Instructions sent during a build run reach it directly. Instructions sent during a review wait and go to the next build run as one batch.
- **Simultaneous actions.** If two people act on the same gate at once, the first action counts and the second person sees what happened.
- **Collision warnings.** Each `build.md` lists the files it expects to touch, so Pumphouse can compare open changes before code is written. It compares them again after every push, using all of each [change's files](#when-gates-reopen). When they overlap, each of those changes shows a warning.
- **Approval inbox.** One page lists everything waiting for a person, across all projects, including interrupted runs and failed checks.
- **History.** Every prompt, command, approval, and comment is recorded with who did it and when.

## Agent runs

- A run has two pods. The **runner** is trusted and holds the agent loop. The **sandbox** is untrusted and holds the code.
- The runner calls the Gemini API directly and sends only commands to the sandbox. Gemini and GitHub credentials never enter the sandbox.
- The app gives each runner short-lived GitHub tokens that work only for that project's repo and cannot report checks, change workflow files, change the repo's settings, or delete it. Runners never have access to the GitHub App's private key.
- The runner keeps its own clean clone of the repo, with Git hooks disabled, and does all rebases and pushes from it. It copies code into the sandbox without credentials, and never runs Git on the sandbox's checkout.
- To return work, the sandbox exports a patch. Git bundles are always refused. The runner treats it as untrusted data and checks that it starts from the expected commit, stays within a size limit, and changes only paths allowed at the current stage. It turns on Git's checks for malformed objects. It rejects submodules, paths inside `.git`, changes to `.github/workflows/`, changes to another change's folder under `changes/`, and links that point outside the repo. It then applies the work to its own clone, commits it, and pushes. If a check fails, nothing is pushed and the error goes back to the agent.
- After `build.md` is approved, the agent edits files and runs commands freely inside the sandbox.
- The runner reaches the sandbox through a small command server in the sandbox image, which runs commands and transfers files. The runner treats everything it returns as untrusted.
- The sandbox accepts connections only from its own run's runner, and only on the command server's port. It has no access to runners, the cluster, or Google metadata services, and outbound access only to the **approved hosts**, through the [outbound proxy](#outbound-proxy).
- The cluster controller creates both pods and the network rule that pairs them, and gives the runner the sandbox's address. The runner has no Kubernetes credentials.
- Approved hosts are one fixed list in the installation's configuration file. It applies to every project's sandboxes, previews, staging, and production, and starts with the main package registries, npm and PyPI.
- Only the owner can change the list, by editing the file and running `make up`. It cannot be changed in the app.
- Every project uses the same sandbox image, which is built from this repo and includes Python and TypeScript. Supporting another language means adding it to that image.
- Container images are built in CI, not in the sandbox.
- The runner pushes only to the change's own branch.
- Changes to `.github/`, `Dockerfile`, `pumphouse.yaml`, `AGENTS.md`, or a **dependency file** are highlighted during review. Dependency files are manifests, lockfiles, and package registry settings, such as `package.json`, `package-lock.json`, and `.npmrc`. Their names are listed for each language with the sandbox image in this repo, so a project cannot change the list.
- Runs never pause. A run ends, and its pods shut down, when it has to wait for a person or a spending limit, or when it is interrupted because its runner or sandbox was evicted.
- If Gemini limits the runner's rate or the app cannot be reached, the runner keeps trying for up to five minutes, then ends the run as interrupted. Any history it has not sent to the app is lost.
- Approving or rejecting a gate starts the next run, if the change needs one. Pumphouse never restarts an interrupted run, or one that reached the spending limit, by itself. The change appears in the approval inbox, and a developer continues it with a button or an instruction. The new run continues from the change's last pushed commit and recorded history, and work that was not pushed is done again. A review starts over from the beginning.
- The runner is written in Elixir and calls Gemini's REST API. It runs under gVisor, because it holds credentials while it reads untrusted Git data.
- Agents can use only the tools that Pumphouse defines, which run commands and transfer files in the sandbox. Gemini's built-in tools, such as Google Search, URL context, and code execution, are turned off, because they would bring in outside content without passing through the sandbox's limits.
- Agents never receive GitHub issues, comments, or reviews, whoever wrote them. Anyone can post those on a public repo. A developer who wants an agent to see one can paste it into an instruction.
- Text from repos, packages, and command output is treated as untrusted input. It cannot satisfy a gate or expand the agent's access.

### Models and budgets

- Every project and stage uses one model, which is set in the installation's configuration file. The default is `gemini-3.8-flash`.
- Model calls use Gemini's paid tier. The free tier allows only 20 requests per day for the default model, which is less than one run is likely to need, and its terms do not allow apps offered to people in the European Economic Area, Switzerland, or the United Kingdom. See [milestone 0](../../milestone-0.md#d-gemini-api).
- A key's tier follows its Google Cloud project, so the key comes from a project with billing.
- Each project has one monthly spending limit, which is $20 by default.
- Before every model call, the runner checks with the app that the project's limit has not been reached. After the call, it reports the actual cost. Spending can go over the limit by at most the cost of the calls already in progress.
- If the limit has been reached, the run ends and the change appears in the approval inbox. Once the owner raises the limit or a new month begins, a developer can continue the run.
- Compute is limited by count. By default, each project can have three active runs, and the owner can change the limit. Rebases and conflict fixes do not count toward it.
- Runs over the limit wait their turn.
- Google Cloud budget alerts are a second warning, because they do not stop spending by themselves.

## Human-only access

There are two ways in, and each creates a **human session** that lasts up to 8 hours:

| Session   | How it starts                                                               | Roles                       | Renewal          |
| --------- | --------------------------------------------------------------------------- | --------------------------- | ---------------- |
| Viewer    | The visitor passes Cloudflare Turnstile, and the server verifies the result | Viewer                      | A new captcha    |
| Signed-in | The user signs in with GitHub. There is no captcha.                         | Owner, Developer, or Viewer | Signing in again |

- Signing in replaces a viewer session. A GitHub user who is neither the owner nor invited can only be a viewer.
- Sign-in uses its own GitHub OAuth app, separate from the GitHub App that manages repos. It requests no scopes, so it can read only public profile information.
- Each sign-in attempt uses PKCE and a single-use `state` value tied to the browser that started it. The server refuses a callback without a match.
- The server uses the person's GitHub token once, to read their numeric ID and username, and then discards it. The token is never stored or logged.
- Rate limits apply per user, per viewer session, and per address. Sign-in attempts are limited per address.

Enforcement:

- Every page, LiveView connection, and API request needs a human session, except the captcha page, the sign-in flow, and the machine endpoints below.
- The app has no public address. Its main listener is reached only through the tunnel, and it accepts only requests that carry a secret added by the Worker. The Worker adds that secret only to requests for the app's hostname, so project sites never receive it.
- A separate internal listener serves only the [machine endpoints](#machine-endpoints) for runners, the cluster controller, and the owner's `make` commands. The router has no route to it, and network rules admit only those callers.
- The server checks the session and role on every LiveView action, not only when a page connects.
- The server rejects every state-changing request from a viewer session, except signing in and ending the session. Hiding controls in the page is not enough.
- Open LiveView connections are closed when their session expires, the user signs out, or their access is revoked.
- LiveView connections and state-changing requests must come from the app's own origin.
- Every cookie set by the app uses the `__Host-` prefix, which limits it to one hostname and stops project sites on other subdomains from setting or replacing it. These cookies are also `Secure` and `HttpOnly`. Session cookies without the prefix are ignored.
- The app applies rate limits to LiveView actions, because the Worker sees each connection as a single request.
- Browsers never read from or write to the database directly.
- Previews, staging, and production sites are public. They need no captcha or sign-in.

The captcha and GitHub sign-in run only on the app's hostname, and session cookies are limited to it. Project code therefore never sees a Pumphouse session.

### Displaying untrusted content

Stage files, diffs, command output, agent messages, and comments can all contain content chosen by an attacker, and they appear on the same pages where people approve work. The app treats all of them as untrusted.

- Markdown is rendered without raw HTML, and the result is sanitized against a fixed list of allowed elements. Links can use only `http`, `https`, and `mailto`, and images from other sites are not loaded.
- Everything else is shown as escaped plain text, with terminal control codes removed.
- Nothing in a stage file or diff is hidden from the approver. HTML and HTML comments in Markdown appear as text, and invisible and text-direction Unicode characters appear as visible markers.
- A strict Content Security Policy allows scripts only from the app's own origin and blocks inline scripts. The captcha page also allows Turnstile.
- No page of the app can be shown in a frame, on any site, including project sites and the app itself.

### Machine endpoints

These callers do not use a human session. None of their endpoints can approve a gate.

| Caller             | Proof of identity                                                                            | Can do                                                                                                        |
| ------------------ | -------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------- |
| GitHub webhooks    | Webhook signature                                                                            | Report repo events                                                                                            |
| CI jobs            | GitHub identity token from the [shared workflow](#ci-trust)                                  | Report results and the digests of published images                                                            |
| Runner pods        | Run token                                                                                    | Read and update their own run, check the budget, report costs, and get GitHub tokens for their project's repo |
| Cluster controller | Kubernetes service account token issued for the app                                          | Read what should be running, and report what is and whether it is healthy                                     |
| `make` commands    | The owner's Google identity, listed in the configuration file and with access to the cluster | Stop runs, delete a project, and check health                                                                 |

- The app issues each **run token** for one run. The controller gives it only to that run's runner pod. It expires after an hour, the runner can renew it while the run is active, and the app revokes it when the run ends. An expired token cannot be renewed.
- The owner's `make` commands reach the internal listener through the cluster's API, so they still work while the offline page is up.

## Delivery

- The agent opens a pull request once its checks pass in the sandbox.
- CI runs the project's lint, test, and build commands, builds its image, and checks that a container started from it becomes healthy, under the rules in [CI trust](#ci-trust). The [fresh review](#fresh-review) runs in Pumphouse, not in CI, so CI needs no Gemini credentials.
- The health check runs inside the CI job, not against the preview. It needs no login or secret. People check how the change looks and works in the preview.
- Each open pull request from a Pumphouse branch gets a preview. Closing the pull request removes it, and previews [sleep](#sleeping-sites) after 24 hours.
- Pull requests are merged by rebase. Merge commits are disabled.
- GitHub rules on `main` require the branch to be up to date and a passing `pumphouse/ready` check. Only Pumphouse's GitHub App can report that check, and nobody can bypass it.
- The check passes for a commit only when CI has passed on that exact commit, its review is complete, and every gate up to and including the pull request gate is approved. The one exception is an [emergency workflow upgrade](#emergency-workflow-upgrade).
- Only the GitHub App can update `main`, and it merges a pull request once the check passes. Developers get no write access to project repos through Pumphouse. Whoever administers the [GitHub organization](#creating-the-app-and-projects) that owns the repos can still change these rules.
- Each project merges one change at a time. The next approved change waits, is rebased, and must pass its tests and review again. Its Test and pull request approvals carry over only if [no gates reopen](#when-gates-reopen).
- Merging builds one container image, creates a [release](#releases), and deploys it to staging.

Project repos are public, which adds these rules:

- Pull requests from forks do not run CI, and get no secrets, no cloud access, and no preview.
- Secret scanning and push protection are enabled.
- The app reminds developers that intents, specs, and builds are public, that anyone can open previews and staging sites, and that viewers can see comments and run history.

### Failed checks

- When CI or a preview deployment fails on a change, the change appears in the approval inbox with the error. Nothing starts by itself.
- A CI run that ends without reporting a result to Pumphouse counts as failed.
- A "Send to agent" button sends the error to the agent as an instruction from the developer who pressed it. If a review is running, it waits like any other instruction. A failure is dropped from the inbox once its commit is no longer the latest.
- Any developer can rerun a failed job without a new commit, for failures caused by infrastructure and not by the change.

### Sleeping sites

- A preview or staging site scales to zero 24 hours after it was last deployed or woken, even if someone is using it. Production sites do not sleep.
- A visit never wakes a site or keeps it running. The router answers with a page that says the site is asleep and links to its page in Pumphouse.
- The owner and developers can wake a site from that page with a "Wake preview" or "Wake staging" button. A new deployment also wakes it.
- Sleeping does not change a release's state.

### Releases

A **release** is one image built from `main`. It **contains** every change merged up to its commit. Its **change list** shows only the changes that the release now in production does not contain. Releases are numbered within each project, separately from changes.

| State    | Meaning                                                                                   |
| -------- | ----------------------------------------------------------------------------------------- |
| Building | The image is being built and deployed to staging                                          |
| Waiting  | It is the newest release, was healthy in staging, and has not been live                   |
| Live     | It is in production                                                                       |
| Retired  | It was healthy in staging, but a newer release was created or another release replaced it |
| Failed   | Its build or staging deployment failed, or a newer release was created before it ended    |

These are the only allowed transitions:

| From     | Event                                                                | To       |
| -------- | -------------------------------------------------------------------- | -------- |
| None     | A project is created, or a change merges                             | Building |
| Building | The staging deployment is healthy                                    | Waiting  |
| Building | The build or staging deployment fails, or a newer release is created | Failed   |
| Failed   | A developer retries it                                               | Building |
| Waiting  | Its production deployment is healthy                                 | Live     |
| Waiting  | A newer release is created                                           | Retired  |
| Live     | Another release goes live                                            | Retired  |
| Retired  | Its production deployment is healthy                                 | Live     |

**Approval and deployment**

- Only a Waiting release can be approved for production, and only the newest release can be retried. A developer who does not want to ship a release leaves it waiting, and the next merge retires it.
- A Retired release can go live in only two ways: by [rollback](#releases), or by finishing a production deployment that was approved before it was retired.
- The approval page shows the release's change list, so nobody ships a change without seeing it. An approval applies only to that release and that list.
- After approval, the cluster controller deploys the same image that was tested in staging.
- Each project runs one production deployment at a time, including rollbacks. No other release can be approved or rolled back to until it finishes. Merges can still create releases in the meantime.
- If a production deployment fails, the release that was live stays live, and the other release keeps its state. Trying again takes a new approval, if that release is still Waiting, or a new rollback.
- A retry after a build failure rebuilds the image from the same commit, unless an [emergency workflow upgrade](#emergency-workflow-upgrade) has happened since. A retry after a staging failure uses the existing image.
- A project's first release contains only the starter project and goes to production without approval.

**Rollback**

A developer can roll back to one release: the one that was live just before the current one. If there is none, the rollback button is disabled and the page explains why. The release that was replaced becomes Retired. It is now the one that was live before, so a second rollback restores it.

### CI trust

Project code, including its tests and `Dockerfile`, is untrusted in CI. Workflow files are protected from it: the runner rejects any change to `.github/workflows/`, and GitHub refuses one pushed with a runner's token, because those tokens lack the workflow permission.

- CI runs through a shared workflow stored in this repo. Each project repo has a small workflow file that calls it at the **accepted version**. Pumphouse adds the file when it creates the project, and changes it only in an [emergency upgrade](#emergency-workflow-upgrade). The shared workflow takes no settings from its caller and reads commands only from `pumphouse.yaml`.
- CI runs on every push to `main` or a change's branch, and not on pull request events, because GitHub runs those on a temporary merge commit. Pumphouse records every result. It acts on a change's results only once the change has a pull request, and on a result from `main` only once its commit has a release. A new release uses a result that was already recorded for its commit.
- The installation's configuration file names the one accepted version as a full commit SHA, because a tag or branch can be moved to different code. `make up` applies it to both Pumphouse and Google Cloud, so the running app cannot change it. It changes only in an [emergency upgrade](#emergency-workflow-upgrade).
- Jobs that run project commands or build images have no identity token, secrets, or cloud access. They pass their output to later jobs as files.
- Separate jobs publish images and report results. They can request an identity token, and they never run project code or start its image.
- Pumphouse accepts a CI request only if its identity token names the shared workflow at the accepted version and the project's own repo and commit. The repo is matched by GitHub's numeric ID, because a deleted repo's name can be used again. The reported result comes from GitHub's status for the earlier jobs, not from anything project code wrote.
- Google Cloud checks the same identity, including the repo's numeric ID, before it accepts an image. Each repo can publish only its own project's images. Change branches can publish only preview images, and release images are accepted only from `main`.
- If the app cannot be reached, the job that reports results keeps trying for up to five minutes, then fails.
- CI never deploys and has no access to the cluster. It reports the digest of each image it publishes, and Pumphouse records the digest only if the request passes every check in this section.
- The app records which digest should run in each environment, and the [cluster controller](#architecture) deploys exactly that digest. A release's digest is recorded for production only after the release is approved.
- Deployments and rollbacks do not run CI. Only a retry after a build failure runs the workflow again, on the release's own commit.
- A change can still weaken its own tests or the commands in `pumphouse.yaml`. Fresh review and the pull request gate are the protection against that.

#### Emergency workflow upgrade

If the shared workflow has a security problem, the owner puts the fixed version's commit SHA in the configuration file and runs `make up`.

1. Pumphouse and Google Cloud start accepting only the new version. Results and images from the old one are refused from then on.
2. The app updates the workflow file on each project's `main`, in a commit that changes only the version. It retries until every project is updated.
3. Open changes pick up the new file at their next rebase, which they need before they can merge. [When gates reopen](#when-gates-reopen) defines which approvals they keep.

- The app reports the `pumphouse/ready` check for this commit without CI, a review, or gates. This is the only exception to the rules for that check. The change of version is approved by the owner running `make up`.
- The commit does not create a release. Releases that are already built can still be deployed or rolled back to, because neither runs CI.
- A release whose build had failed or was still running at the time of the upgrade cannot be rebuilt, because its commit names the old version. The next merge creates a new release.

### Project isolation

Previews, staging, and production all run project code, and previews run it before anyone has approved the result. All three are treated as untrusted, like the sandbox.

- Every project container runs under gVisor, as a non-root user with no added privileges.
- Each project has separate namespaces for previews, staging, and production. Each namespace has a quota based on the limits the owner sets.
- Project pods have no Google identity and no Kubernetes credentials, and cannot reach the cluster API or Google metadata services.
- Inbound traffic comes only from the router. Project pods cannot reach the app, runners, sandboxes, other projects, or their own project's other environments. Previews of the same project cannot reach each other.
- Outbound traffic is blocked except to the [approved hosts](#agent-runs), through the [outbound proxy](#outbound-proxy).
- Images are pulled by the cluster, so project pods hold no registry credentials.

### Outbound proxy

Sandboxes and project pods reach the approved hosts only through a small proxy in the cluster. GKE's own hostname rules are not enough. They filter by IP address, so approving one site behind a content delivery network also approves others that share its address, and they do not limit DNS lookups.

- Network rules block all other outbound traffic from these pods, including DNS. The pods are given the proxy's cluster address, so they do not need DNS to find it.
- The proxy accepts only HTTPS connections. It checks both the host that the client asks for and the host named in the TLS handshake, and refuses the connection unless both are approved.
- The proxy looks up hostnames itself, and refuses any that lead to a private, cluster, or metadata address.
- Programs must support the standard proxy environment variables, which Pumphouse sets in every sandbox and project pod. Programs that ignore them have no outbound access.
- The proxy has no Google identity, Kubernetes credentials, or secrets. It is Squid, which passed the checks in [milestone 0](../../milestone-0.md#a-outbound-proxy).

Pumphouse's own pods do not use the proxy. The tunnel, app, controller, and runners can reach any public address, but only on the ports they use. The router can reach only the app and project pods.

## URLs

Pages use resource URLs, so every view can be linked to and reloaded. The API lives under `/api`, uses the same resource names, and serves only sessions and the [machine endpoints](#machine-endpoints).

```
/session
/session/github
/approvals
/invitations
/projects
/projects/new
/projects/:project
/projects/:project/history
/projects/:project/settings
/projects/:project/changes
/projects/:project/changes/:change
/projects/:project/changes/:change/intent
/projects/:project/changes/:change/spec
/projects/:project/changes/:change/build
/projects/:project/changes/:change/comments
/projects/:project/changes/:change/approvals
/projects/:project/changes/:change/runs
/projects/:project/changes/:change/runs/:run
/projects/:project/changes/:change/reviews
/projects/:project/changes/:change/reviews/:review
/projects/:project/changes/:change/preview
/projects/:project/releases
/projects/:project/releases/:release
/projects/:project/releases/:release/approvals
/projects/:project/environments/:environment
/projects/:project/environments/:environment/deployments
```

GitHub returns people to `/session/github` after they sign in. A review's page lists its findings, and project settings include the monthly spending limit and compute limits.

People act through LiveView events on these pages, such as approving a gate, starting a run, or promoting a release. Events and API requests use the same authorization and business logic.

API requests create or update resources instead of using verbs in URLs:

| Action                                           | Request                                                               |
| ------------------------------------------------ | --------------------------------------------------------------------- |
| Start or end a session                           | `POST /api/session` or `DELETE /api/session`                          |
| Report a GitHub event                            | `POST /api/github-events`                                             |
| Report CI results and image digests              | `POST /api/projects/:project/changes/:change/results`                 |
| Report a release's build result and image digest | `PATCH /api/projects/:project/releases/:release`                      |
| Read or update a run, its costs, and the budget  | `GET` or `PATCH /api/projects/:project/changes/:change/runs/:run`     |
| Get a GitHub token for a run                     | `POST /api/projects/:project/changes/:change/runs/:run/github-tokens` |
| Renew a run token                                | `POST /api/projects/:project/changes/:change/runs/:run/tokens`        |
| Delete a project                                 | `DELETE /api/projects/:project`                                       |
| Read or report cluster and deployment state      | `GET` or `PATCH /api/cluster-state`                                   |
| Stop runs or check health                        | `PATCH` or `GET /api/installation`                                    |

### Hostnames

The domain is set in the installation's configuration file. The examples below use `example.com` and a project named `shop`.

Cloudflare's free certificate covers one subdomain level, so each hostname uses a single label. Project names must be 3 to 40 characters long and use only lowercase letters, digits, and single hyphens. They must start with a letter, cannot end with a hyphen, and cannot be reserved names such as `app`, `new`, `www`, and `pumphouse`. `www` is the hostname of the [marketing site](#marketing-site), and `pumphouse` is the name of this repo in the same GitHub organization.

| Purpose    | Hostname                    |
| ---------- | --------------------------- |
| App        | `app.example.com`           |
| Marketing  | `www.example.com`           |
| Production | `shop.example.com`          |
| Staging    | `shop--staging.example.com` |
| Preview    | `shop--0042.example.com`    |

A preview's hostname uses its change number.

The bare domain, `example.com`, redirects to `www.example.com`, even while the app is offline.

Hostnames are automatic. `make up` creates these once:

- Proxied DNS records for `*.example.com` and `example.com`.
- Worker routes that cover both.
- A tunnel that sends all app and project traffic to a router inside the cluster.

Adding a project, staging site, or preview only adds a routing rule in the cluster. DNS and certificates do not change, so the running app holds no Cloudflare DNS credentials.

Projects cannot use their own domains.

### Marketing site

The marketing site at `www.example.com` is not part of the installation.

- The repo is in the same [GitHub organization](#creating-the-app-and-projects) as this one. The GitHub App must never be given access to it.
- The site is static files served by its own Cloudflare Worker. Its repo creates that Worker, its route, and its DNS record. The route is more specific than the wildcard route, so Pumphouse's Worker never receives requests for `www`.
- The site is public and needs no captcha or sign-in. It never receives Pumphouse's cookies or the Worker's secret.
- `make up`, `make offline`, and [full teardown](#full-teardown) do not affect it.
- The owner deploys it by hand. Its CI holds no Cloudflare token, because one that can deploy the site might also be able to change Pumphouse's Worker.

## Architecture

| Component                                              | Choice                                    | Paid to                        |
| ------------------------------------------------------ | ----------------------------------------- | ------------------------------ |
| Front door, captcha, offline page                      | Cloudflare Worker, Tunnel, and Turnstile  | Cloudflare (free plan)         |
| Web app and API                                        | Elixir with Phoenix LiveView, in one pod  | Google Cloud                   |
| Changes to the cluster                                 | Small Elixir controller, in its own pod   | Google Cloud                   |
| State and history                                      | SQLite on a persistent disk               | Google Cloud                   |
| Live updates                                           | Phoenix PubSub                            | Included in the app            |
| App, runners, sandboxes, previews, staging, production | One GKE Autopilot cluster                 | Google Cloud                   |
| Sandbox isolation                                      | gVisor and network policies, on Spot      | Google Cloud                   |
| Preview, staging, and production isolation             | gVisor, namespaces, and network policies  | Google Cloud                   |
| Outbound traffic from sandboxes and projects           | Open source proxy in its own pod, on Spot | Google Cloud                   |
| Container images                                       | Artifact Registry                         | Google Cloud                   |
| Model                                                  | Gemini API                                | Google (paid tier)             |
| Repos and CI                                           | GitHub and GitHub Actions                 | GitHub (free for public repos) |

The Worker's free plan allows 100,000 requests per day across all hostnames. Its routes must be set to fail closed. Otherwise, traffic above the limit would skip the human check and the offline page.

The app runs as a single pod on Spot because SQLite allows one writer. Deployments and Spot interruptions cause short outages, after which LiveView pages reconnect. GitHub does not resend events that the app missed, so each time the app starts, it reads the current state of every open change's branch, pull request, and CI from GitHub, and the CI of any release that is still building. The database's disk belongs to the `data` stack, so it outlives the pod and the cluster. There is no other copy of the database.

The app cannot change the cluster itself. It records what should be running, and a small **cluster controller** reads that record and makes the changes.

- Only the controller deploys. It reports whether each deployment became healthy, and the app updates the release or preview to match.
- The controller has no public route and accepts no inbound traffic.
- It can manage only the kinds of resources Pumphouse uses: project namespaces, quotas, network rules, routes, and workloads, plus runner and sandbox pods. It checks each request against fixed templates and cannot change its own permissions.
- In Google Cloud, it can manage only the projects' image repositories and the rules that let each project's CI publish to them. It creates these with the project. A resource tag that it cannot change keeps it away from Pumphouse's own images.
- [Secrets](#secrets) lists where each credential is kept and what can use it.

The Worker is a small TypeScript program. The rest of Pumphouse's own code is Elixir.

### Typed Elixir

The app, runner, and controller use typed Elixir wherever possible. This applies to Pumphouse's own code, not to projects.

Elixir 1.20 infers types and reports violations at compile time, but it has no syntax for declaring typed structs or function signatures yet. Pumphouse relies on the compiler alone and does not use Dialyzer. Code is written to give the compiler as much type information as possible.

- Use the latest stable Elixir release, starting from 1.20.
- Functions match on structs and use guards in their heads, so the compiler can infer and check argument types.
- Typespecs are not required, because nothing would check them and they could become wrong unnoticed.
- Domain data uses structs with enforced required keys or Ecto schemas, not loose maps.
- Fixed sets of values, such as roles, stages, and run states, are atoms, matched explicitly without catch-all clauses.
- Data from forms, LiveView events, webhooks, runners, and Gemini is validated and converted to these types where it enters the app. Code past that point never handles raw input.
- Phoenix components declare their inputs with `attr` and `slot`.
- CI compiles with warnings as errors, so any type violation the compiler finds fails the build.
- Tests cover what the compiler cannot check, especially struct field types, messages between processes, and LiveView assigns.
- When Elixir gains native typed structs and signatures in a stable release, Pumphouse adopts them.

The Worker uses TypeScript in strict mode.

### Creating the app and projects

The domain needs some setup by hand before `make up` can run:

1. Register the domain.
2. Add the domain to a Cloudflare account on the free plan.
3. Turn off DNSSEC at the registrar, then replace its nameservers with the two that Cloudflare assigns.
4. Wait for Cloudflare to show the domain as active. DNSSEC can then be turned on again through Cloudflare.
5. Create a Cloudflare API token for the `make` commands, limited to this account and domain.

GitHub also needs some setup by hand:

1. Create a GitHub organization used only for this installation. It also holds this repo and the [marketing site's](#marketing-site) repo.
2. Create the GitHub App in that organization, and allow it to be installed only there.
3. Install it with "Only select repositories", not "All repositories". If GitHub requires at least one repo, select an empty placeholder. GitHub automatically gives the App access to each repo it creates, so it can reach project repos and nothing else. It must never be given access to this repo or the marketing site's.
4. Create the GitHub OAuth app used for [sign-in](#human-only-access).

After that:

- `make up` creates the installation from a configuration file, which also names the [owner](#roles), in a Google Cloud project that the owner has already created with billing. Running it again applies configuration changes and creates anything missing. If the app was taken offline with `make offline`, `make up` changes nothing and tells the owner to run `make online` first.
- Creating a project in the app creates its repo in the GitHub organization from the starter project, its namespaces, its image repositories, its hostnames, and its first staging and production deployments.
- The starter project meets the [project contract](#project-contract) and has no chosen language or database.
- Projects share the app's cluster.

Infrastructure is split into three Terraform stacks:

| Stack      | Contains                                                                                                                                    |
| ---------- | ------------------------------------------------------------------------------------------------------------------------------------------- |
| `edge`     | Cloudflare DNS, Worker, tunnel, and offline page                                                                                            |
| `data`     | The app's database disk, secrets, the GitHub App's signing key, Pumphouse's own container images, and the identity rules CI uses to sign in |
| `platform` | The cluster and everything in it, including the app                                                                                         |

Terraform state is kept in a storage bucket that belongs to no stack. `make up` creates the bucket before it first runs Terraform. The state contains [secrets](#secrets), so public access to the bucket is blocked and only the owner's Google identity can read or change it. The identities of the app, runners, controller, and CI have no access.

The controller creates each project's image repositories while the app runs, so they are not part of any stack. [Deleting a project](#deleting-a-project) deletes its repositories.

### Secrets

| Secret                         | Created by | Kept in                                             | Used by         |
| ------------------------------ | ---------- | --------------------------------------------------- | --------------- |
| GitHub App private key         | Owner      | Cloud KMS, which signs with it but never reveals it | App             |
| GitHub App webhook secret      | Owner      | Secret Manager                                      | App             |
| GitHub OAuth app client secret | Owner      | Secret Manager                                      | App             |
| Gemini API key                 | Owner      | Secret Manager                                      | Runners         |
| Turnstile secret key           | `make up`  | Secret Manager and Terraform state                  | App             |
| Session signing key            | `make up`  | Secret Manager and Terraform state                  | App             |
| Worker's secret                | `make up`  | Cloudflare, Secret Manager, and Terraform state     | Worker and app  |
| Tunnel token                   | `make up`  | Secret Manager and Terraform state                  | Tunnel          |
| Cloudflare API token           | Owner      | Nowhere in Pumphouse                                | `make` commands |

- Each secret in Secret Manager can be read only by the identity that uses it, and the owner.
- The configuration file never contains secrets, but it does contain the owner's Google account. This repo is public, so Git ignores the file, and the owner keeps a private copy. The repo has an example file to start from.
- `make up` asks for any missing secret that the owner creates, and sends it straight to Secret Manager or Cloud KMS. These secrets never enter Terraform state. The owner deletes the downloaded copy of the private key afterward.
- The owner supplies the Cloudflare API token in an environment variable. It is not kept in Google Cloud, so `make offline` works without it.
- `docs/secrets.md` documents how to replace each secret, with the exact commands, both routinely and after a leak. Replacing one can cause a short outage or sign everyone out, but loses no data.

### Deleting a project

Only the owner can delete a project, either in the app or with `make destroy PROJECT=<name>`, and must type its name to confirm. The app must be running. The confirmation warns that the GitHub repo will be deleted too. Pumphouse cannot undo a deletion.

1. Pumphouse stops the project's runs and takes its sites offline.
2. The cluster controller removes the project's namespaces, routes, and image repositories, and its CI's permission to publish.
3. The GitHub App deletes the repo, including its code, issues, and pull requests. Forks that other people made are not affected.
4. Pumphouse removes the project's records and history from the database.

If a step fails, the project is shown as being deleted and Pumphouse retries until it succeeds. A repo that is already gone counts as deleted. The project's name can be reused once deletion finishes.

`make destroy` asks the app to delete the project with the steps above, and waits for them to finish. If the app is offline or does not respond, the command changes nothing and tells the owner to bring the app back with `make online` first. If the app cannot be brought back, [Full teardown](#full-teardown) is the backup.

If the app is taken offline during a deletion, the deletion continues when the app returns.

### Repairing projects

The database is the record of what should be running. The controller regularly compares it with the cluster and creates whatever is missing, which repairs project resources that were deleted by mistake. These deployments use the stored images. They do not run CI, need approval, or change any release's state. Sites that were asleep stay asleep.

### Image retention

- Release images are kept until their project is deleted, so any site can be woken, repaired, or rolled back. They cost little to store.
- A preview's image is deleted when its pull request closes.

## Offline switch

| Command                       | Effect                                                                                                                                  |
| ----------------------------- | --------------------------------------------------------------------------------------------------------------------------------------- |
| `make offline`                | Shows the offline page on the app and every project site, stops active runs, and scales all workloads to zero                           |
| `make online`                 | Restores the workloads, checks their health, and then removes the offline page                                                          |
| `make destroy PROJECT=<name>` | [Permanently removes](#deleting-a-project) one project, including its GitHub repo, sites, images, and records. The app must be running. |

- The offline page goes up first and comes down last. If a production site is not healthy, `make online` names its project and leaves the page up. `make online FORCE=1` removes the page even if the app or a site is not healthy, which also lets the owner run `make up` to fix the problem.
- `make offline` gives the app two minutes to stop active runs. If the app does not respond, everything is scaled to zero anyway, and those runs are treated as [interrupted](#agent-runs) once the app returns. Either way, it deletes any runner and sandbox pods that are left.
- The page is served at the requested URL with status 503, so links still work after the app returns.
- The offline setting is stored in Cloudflare and changed through Cloudflare's API, so it does not depend on Google Cloud.
- Nothing is deployed while the app is offline, and CI jobs that try to report a result fail with a clear message once they stop retrying. When the app returns, any build or deployment that did not finish counts as failed, following the [release rules](#releases), so a developer can try it again.

### Full teardown

Removing a whole installation is a manual procedure, not a command. This repo documents it, with the exact commands, in `docs/teardown.md`. It cannot be undone.

1. While the app is running, delete every project, which also removes its GitHub repo and images. If the app cannot run, the owner deletes the project repos in GitHub and the image repositories in Google Cloud by hand.
2. Run `make offline`.
3. Use Terraform to destroy the `platform`, `data`, and `edge` stacks, in that order.
4. Delete the bucket that holds the Terraform state.

The domain registration, the Google Cloud projects, the GitHub organization with its GitHub App and OAuth app, the [marketing site](#marketing-site), and forks that other people made are left in place. Afterward, no offline page is served, and the bare domain no longer redirects to the marketing site.

## Look and feel

- Dark theme only: near-black background, thin borders, generous spacing, and little decoration.
- Monospace type for IDs, commands, and logs. Sans-serif for everything else.
- The highlight color is bright green, starting from `#39FF88`. It is reserved for primary actions and items waiting for a person.
- Work in progress uses blue, and its icon pulses slowly. Passed checks and healthy sites use a soft green that is duller than the highlight color. Anything inactive, such as a sleeping site, is gray. Failures use red. Every status has an icon and words, so color is never the only signal.
- Text contrast meets WCAG AA. All actions work from the keyboard, and motion respects the reduced-motion setting.

## Expected monthly cost

| Item                           | Estimate                                                                |
| ------------------------------ | ----------------------------------------------------------------------- |
| Cluster management fee         | $73, covered by Google's $74.40 monthly credit                          |
| Routing pods                   | $3–10                                                                   |
| App pod on Spot, with its disk | $3 (pod sizes at list prices)                                           |
| Cluster controller pod on Spot | $1 (pod sizes at list prices)                                           |
| Production pod, per project    | $3                                                                      |
| Staging pod, per project       | $0.10 per day while awake                                               |
| Open preview                   | $0.10 per day while awake                                               |
| Running sandbox                | $0.02 per hour                                                          |
| Running runner                 | $0.01 per hour (pod sizes at list prices)                               |
| Outbound proxy on Spot         | $1 (pod sizes at list prices)                                           |
| Signing key in Cloud KMS       | Less than $1                                                            |
| Gemini, per typical change     | $1–2 at prices from 2027-01-01 (rough guess)                            |
| Stored images                  | $0.10 per GB after the first 0.5 GB                                     |
| Node addresses                 | $4–9                                                                    |
| Domain                         | Varies, billed yearly                                                   |

With one project whose staging site is asleep, the idle total is about $17, plus the domain. [Costs](../../costs.md) shows how this was worked out.

The credit covers one Autopilot cluster per billing account. The installation needs a billing account whose credit is not already used by another cluster. Otherwise, it costs about $73 more per month.

Pod and sandbox estimates assume small workloads. Projects that need more memory or have heavy builds cost more.

Compute falls to about zero while the app is offline. Stored images and the database disk still cost a small amount.

## Milestones

### 0. Platform checks

- [x] Every item in [To verify during milestone 0](#to-verify-during-milestone-0) is tested with a small prototype. Its result is recorded, and this spec is updated wherever a fallback is needed.

### 1. Thin slice

One developer and two projects, one in Python and one in TypeScript, each from intent to a live preview. This milestone covers that path, continuing a run that was interrupted, the isolation the path depends on, deleting projects, and the offline switch. Until milestone 4, creating a project skips its first staging and production deployments.

The boxes that are still open need a person, and are covered by the [walkthrough](../../../acceptance/milestone-1.md).

- [ ] The owner named in the configuration file signs in with GitHub without an invitation or a captcha.
- [ ] A developer takes a change from intent to a live preview using only a browser, in both the Python and TypeScript projects.
- [x] Both projects begin from the same starter project, and neither needs language-specific code in Pumphouse beyond the sandbox image and the approved host list.
- [x] No code is edited before `build.md` is approved, except to resolve conflicts in code that already exists.
- [x] Requests without a human session are rejected by pages, LiveView connections, and the API, while previews open without one.
- [x] A test inside the sandbox cannot find credentials, reach a runner, look up an outside DNS name, or reach a host that is not approved, even one that shares an approved host's IP address.
- [x] A sandbox accepts connections only from its own run's runner. Another run's runner, another sandbox, and a preview are all refused.
- [x] Git hooks and Git configuration planted in the sandbox never run in the runner, and a patch that fails validation is not pushed, including one that edits another change's folder. A Git bundle is always refused, including one that contains malformed Git objects.
- [x] A preview cannot set or replace a session cookie used by the app.
- [x] Scripts planted in a stage file, a diff, or command output never run in the app. HTML comments and invisible characters in them are visible to the approver.
- [x] No page of the app can be shown in a frame, including from a preview.
- [x] A sign-in callback with a missing, reused, or mismatched `state` is refused, and no GitHub user token is stored.
- [x] The GitHub App cannot change a repo in its organization that it did not create, except the placeholder.
- [x] The identities of the app, runners, controller, and CI cannot read Terraform state, and the app can sign with the GitHub App's private key but cannot read it.
- [x] An instruction posted as a GitHub issue, comment, or review never reaches an agent.
- [x] A test inside a preview cannot find credentials or the Worker's secret, or reach the cluster API, the metadata service, the app, another preview, or a host that is not approved, even one that shares an approved host's IP address. It cannot look up outside DNS names.
- [x] A runner's token is refused for any other run, and after its own run ends.
- [x] The app pod's own credentials cannot change the cluster.
- [x] Project code running in CI cannot obtain an identity token, and CI cannot reach the cluster.
- [x] The runner rejects a patch that changes a workflow file, GitHub refuses the same change pushed with a runner's token, and Pumphouse and Google Cloud refuse results and images that do not come from the shared workflow at the accepted version, or that come from a different repo with the same name.
- [ ] A pull request from a fork gets no CI run, secrets, or preview.
- [x] CI fails when a dependency manifest has no lockfile, or when the setup command changes the lockfile.
- [x] `make offline` shows the offline page on the app and every project site and scales everything to zero, even when the app is not responding. The bare domain still redirects to `www`, and `make online` restores the app, its history, every project, and their open previews. Once projects have releases, staging and production sites run the same images as before, and rollback still works.
- [x] `make up` changes nothing, and says why, if `make offline` took the installation down.
- [x] Deleting a project removes its sites, namespaces, images, cloud access, GitHub repo, and records. If a step fails, deletion is retried until it finishes.
- [x] `make destroy PROJECT=<name>` has the same result as deleting the project in the app, and leaves every other project unchanged. If the app is offline or not responding, it changes nothing and says why.

### 2. Team

The boxes that are still open need two people, and are covered by the [walkthrough](../../../acceptance/milestone-2.md).

- [ ] Two developers see the same run update live, and both can instruct it without either handing over control.
- [x] A change never has two runs working at once.
- [ ] Only the owner can invite people. An invited user signs in with GitHub without a captcha and can act in every project, and any GitHub user who is neither the owner nor invited gets no more than viewer access.
- [x] A GitHub account that takes over the old username of the owner or an invited user gets no more than viewer access.
- [x] A visitor who passes the captcha can view a project without an invitation, and the server rejects every attempt they make to change something.
- [x] An open LiveView connection closes when its session expires or the user's invitation is revoked.
- [x] Rejecting a gate requires a comment, the agent receives it as its next instruction, and the gate stays closed until a developer approves the new result.
- [x] Overlapping `build.md` file lists trigger a warning before code is written, and so does a later push that touches an unlisted file another open change uses.
- [x] The approval inbox lists every waiting gate.
- [x] An approval is refused if the branch has moved since the approver's page was shown, and the history records the commit of each accepted approval.
- [x] On the paid tier, runs make no further model calls once their project's monthly limit is reached, including when several are active. After the limit is raised, a developer can continue them.
- [x] A run that has to wait ends and leaves no running pods. Approving or rejecting a gate starts the next run, if the change needs one. An interrupted run appears in the approval inbox and does not restart by itself.
- [x] After a runner or sandbox is evicted, a developer can continue the run from the last pushed commit without a rebase.
- [x] A project never exceeds its limit on active runs.
- [x] After the app has been unavailable for more than five minutes, a developer can continue the run from the last pushed commit.

### 3. Review

- [x] A pull request cannot be approved or merged until its latest commit has a completed fresh review.
- [x] The first review with findings sends all of them to the build run as one batch, and the fixes are reviewed again, without any action by a person.
- [x] Findings that remain after the automatic fix pass are shown to the approver, do not block approval, and do not start another build run by themselves.
- [x] The Test gate cannot be approved until the automatic fix pass and the review after it finish, and a later push reopens it.
- [x] A major finding in a review after a clean rebase reopens an approved pull request gate, so the change cannot merge until a developer has seen it.
- [x] The pull request gate lists every changed file that the approved `build.md` does not.
- [x] Changes to manifests, lockfiles, and package registry settings are highlighted, in both Python and TypeScript projects.
- [x] A pull request that is behind `main` cannot be approved or merged until it is rebased and its tests, preview, and review finish again.
- [x] A stage does not start until its branch contains the latest `main`, and a conflicting rebase stops it from starting.
- [x] When a rebase reopens the Build gate, the branch keeps its code, and the intent and spec stay approved.
- [x] When two approved changes are waiting, the second is rebased and rechecked after the first merges.
- [x] Each event in the gate table keeps and reopens exactly the gates listed.
- [x] GitHub refuses to merge a pull request if its CI, review, or pull request gate is incomplete, and refuses a merge by anyone other than the GitHub App.
- [x] Approving a Build gate never leads straight to the same gate reopening when the next run starts.
- [x] A failed CI job or preview deployment appears in the approval inbox and starts nothing by itself. A developer can send the error to the agent with one button.
- [x] Closing an unmerged change stops its run, closes its pull request, and removes its preview and image. Its records can still be viewed, its number is not reused, and a merged change cannot be closed.
- [x] An instruction sent during a review reaches the next build run.
- [x] Rebases and conflict fixes go ahead even when a project's limit on active runs is reached.

### 4. Releases

- [x] Creating a project deploys its starter project to staging and production.
- [x] Merging creates a release and deploys it to staging automatically.
- [x] When a second change merges before the first is released, the new release lists both, and the first is Retired and can no longer be approved.
- [x] Production receives the same image as staging, and only after approval.
- [x] A developer can roll back to the release that was live before the current one, a second rollback undoes the first, and a failed rollback leaves the live release running.
- [x] When there is no release to roll back to, the rollback button is disabled with an explanation.
- [x] A failed build, staging deployment, or production deployment can be tried again without another merge, and a failed production deployment leaves the live release running.
- [x] A release created during a production deployment cannot be approved until that deployment finishes, and its change list then reflects what is live. The release being deployed becomes Retired, and still goes live if its deployment is healthy.
- [x] Previews and staging sites sleep 24 hours after they were last deployed or woken, visits do not wake them, and a developer can wake them from Pumphouse.
- [x] Staging and production pods pass the same isolation tests as previews.
- [x] An emergency workflow upgrade updates every project's workflow file, refuses results from the old version, creates no release, and lets open changes merge after a rebase.
- [x] The main pages pass an automated accessibility scan, including WCAG AA contrast.
- [ ] A day of billing for an idle installation with one project projects to less than $25 per month.

## To verify during milestone 0

- An open source proxy can enforce the [outbound proxy](#outbound-proxy) rules on Autopilot at no significant extra cost, and npm and PyPI installs work through it with DNS blocked. The test must include a host that is not approved but shares an approved host's IP address.
- Sandboxes can run as ordinary gVisor pods on Autopilot, and network rules can limit each one's inbound traffic to its own run's runner. They start quickly enough on Spot without paying to keep spare ones running, given the size of an image with both languages.
- Previews, staging, and production can run under gVisor on Autopilot within the pod cost estimates, and the outbound proxy works for them too. Runners can also run under gVisor.
- The terms of Gemini's free tier allow this use in the countries where the app is used. The fallback is the paid tier.
- Google Cloud can limit each repo's CI to its own project's images, accept release images only from `main`, and limit the cluster controller to managing those image repositories.
- GitHub lets a runner's token push a rebased branch that picks up a workflow file already on `main`, as an [emergency workflow upgrade](#emergency-workflow-upgrade) needs. The fallback is for the app to push those rebased branches.

## To verify during milestone 1

The step that first depends on each of these tests it before anything else.

The first three passed on 2026-12-29, and no fallback was needed. A page stayed connected for 63 minutes and reconnected within 10 seconds when the app's pod was replaced. The last one comes to about $17 per month [at list prices](../../costs.md), and still needs a day of billing data.

- A Worker can sit in front of a Cloudflare Tunnel using a wildcard hostname on the free plan. The fallback is to create DNS records for each project through Cloudflare's API.
- LiveView connections stay open reliably through the Worker and the tunnel.
- Cloud KMS can sign the GitHub App's requests with the App's imported private key. The fallback is to keep the key in Secret Manager, readable only by the app's identity.
- The app pod's memory use and current Spot prices keep an idle installation under $25 per month. This one is measured at the end of the milestone, when there is an installation to measure.
