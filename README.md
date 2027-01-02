# Pumphouse

![Pumphouse](docs/logo.png)

Pumphouse is a web app where a team steers AI agents through a shared software project, from the first idea to production. Agents write the plans and the code. Developers decide what moves forward, all in the browser, with no local setup.

[Website](https://www.pumphouse.dev) · [Open the app](https://app.pumphouse.dev)

## How it works

Work is split into **changes**. Each one moves through five stages, and a developer has to open a gate before it goes on.

| Stage  | The agent produces                                   | A developer                                     |
| ------ | ---------------------------------------------------- | ----------------------------------------------- |
| Intent | `intent.md`: what the change is for                  | Accepts the intent                              |
| Spec   | `spec.md`: how it should work, with concerns flagged | Approves the spec                               |
| Build  | `build.md`, then the code                            | Approves the plan before any code is written    |
| Test   | Test results, review fixes, and a live preview       | Checks the preview                              |
| Deploy | A merged pull request, then a release on staging     | Approves the merge, then the production release |

Rejecting a gate takes a comment, which becomes the agent's next instruction.

- **Shared runs.** Anyone on the team can watch an agent live, instruct it, or stop it.
- **Fresh review.** An agent that never saw how the code was written reviews every pull request. The findings of the first review are fixed automatically, before anyone is asked to approve.
- **Collision warnings.** Changes that expect to touch the same files are flagged before their code is written.
- **Hosting.** Every project gets previews, staging, and production on its own subdomains, with rollback.
- **Ordinary repos.** Each project is a public GitHub repo with a `Dockerfile`. The intent, spec, and build plan of every change are kept in it, next to the code.

## Status

Pumphouse runs at [pumphouse.dev](https://www.pumphouse.dev). It is built for small teams, and has some deliberate limits for now:

- Projects are web services in a single container, written in Python or TypeScript.
- Projects have no managed database, secrets, or persistent storage.
- Agents use Gemini as the model provider.

## Architecture

![Diagram of Pumphouse's architecture, showing the trusted and untrusted parts and the requests between them](docs/architecture.svg)

A Cloudflare Worker and Tunnel stand in front of one GKE Autopilot cluster, which runs everything else:

- **App:** Phoenix LiveView with SQLite. It records what should be running, but cannot change the cluster.
- **Controller:** the only program that changes the cluster.
- **Runner and sandbox:** a pair of pods for each agent run. The runner holds the credentials and talks to Gemini and GitHub. The sandbox holds the untrusted code, has no credentials, and can reach only approved hosts, through a proxy.
- **Project sites:** isolated from each other and from Pumphouse with gVisor, namespaces, and network policies.

GitHub Actions tests each project and builds its images. The Worker is written in TypeScript, and the rest of Pumphouse's own code is mostly Elixir. The spec covers the [architecture](docs/changes/0000/spec.md#architecture) in detail, and [AGENTS.md](AGENTS.md#layout) lists what is in each folder.

## Development

You need the versions of Elixir, Erlang, and Node in [.tool-versions](.tool-versions), which [asdf](https://asdf-vm.com) can install. You do not need a cloud account, because development and tests use fakes.

```sh
mix deps.get
mix check                                # Elixir app
(cd worker && npm ci && npm run check)   # TypeScript worker
```

To run the app at http://localhost:4000:

```sh
cd apps/pumphouse
mix phx.server
```

The app refuses requests that did not come through the Worker, so your browser has to send the header `x-pumphouse-worker: worker-secret`. An extension that adds request headers can do this. Limit it to `localhost:4000`.

GitHub sign-in is faked too. To sign in as the installation owner role:

1. Press **Sign in with GitHub**. GitHub does not recognize the fake app, so the sign-in stops there.
2. Copy the value of `state` from the address of that page.
3. Open `http://localhost:4000/session/github?state=<state>&code=1:owner`.

The fakes do not run agents or deploy sites. That takes a real installation.

[AGENTS.md](AGENTS.md) has the app conventions, for people and agents alike.

## Running an installation

1. Set up the domain, Cloudflare, and GitHub by hand, as described in [Creating the app and projects](docs/changes/0000/spec.md#creating-the-app-and-projects). The GitHub organization needs its own public copy of this repo, named `pumphouse`, because every project calls the CI workflow in it. [Before starting](docs/changes/0000/build.md#before-starting) lists the GitHub App's permissions and the tools you need.
2. Create a Google Cloud project with billing, and a Gemini API key on the paid tier.
3. Copy [installation.example.yaml](installation.example.yaml) to `installation.yaml` and [.envrc.example](.envrc.example) to `.envrc`, and fill them in. Git ignores both copies.
4. Install [direnv](https://direnv.net), which loads `.envrc` into your shell, and run `direnv allow`.
5. Run `make up`.

| Command                       | What it does                                                                           |
| ----------------------------- | -------------------------------------------------------------------------------------- |
| `make up`                     | Creates the installation, or applies changes to it                                     |
| `make offline`                | Shows an offline page on every site, and stops everything that costs money by the hour |
| `make online`                 | Brings everything back                                                                 |
| `make destroy PROJECT=<name>` | Deletes one project for good, including its GitHub repo                                |

See [Costs](docs/costs.md).

There are also guides for [replacing secrets](docs/secrets.md) and [removing an installation](docs/teardown.md).

## License

[MIT](LICENSE)
