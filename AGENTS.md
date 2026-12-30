# Working on Pumphouse

Pumphouse is described in [the spec](docs/changes/0000/spec.md) and built according to [the plan](docs/changes/0000/build.md). If the work has to depart from the plan, change the plan in the same commit.

## Layout

| Folder | What it is |
| ------ | ---------- |
| `apps/protocol` | The messages that the programs send each other. Nothing else decodes outside data into them. |
| `apps/pumphouse` | The web app and API |
| `apps/runner` | The trusted half of an agent run |
| `apps/command_server` | The server inside each sandbox |
| `apps/controller` | The only program that changes the cluster |
| `apps/cli` | The owner's commands, which the `Makefile` calls |
| `worker` | The Cloudflare Worker |
| `images`, `infra`, `starter` | Container images, Terraform stacks, and the starter project |
| `acceptance` | Tests and walkthroughs for the real installation |

## Commands

- `mix check` checks formatting, compiles with warnings as errors, and runs all Elixir tests.
- `mix test --include browser` in `apps/pumphouse` also opens hostile content in a real browser, and scans the main pages for accessibility problems. Run `npm ci && npx playwright install chromium` in `test/browser` first.
- `npm run check` in `worker` checks and tests the Worker.
- `make up` creates or updates the real installation. `docs/secrets.md` says how to replace its secrets, and `docs/teardown.md` how to remove it. `acceptance/milestone-1.md` to `milestone-4.md` are its walkthroughs, and each script in `acceptance` says how to run it.
- `mix phx.server` in `apps/pumphouse` starts the app on port 4000 with fakes. It needs the Worker's secret in an `x-pumphouse-worker` header.

## Conventions

- Functions match on structs and use guards in their heads, so the compiler can check argument types.
- Fixed sets of values are atoms, matched without catch-all clauses.
- Data from outside is validated once, where it enters. Code past that point never handles raw input.
- Only `Pumphouse.Changes.Gates` may change the state of a gate.
- Every LiveView event is listed in `PumphouseWeb.Access` with the role it needs. An event that is not listed is refused.
- Text from repos, agents, and people is shown only through the `untrusted` and `markdown` components.
- Comments hold only the most important, high level information, in complete sentences without dashes or semicolons.
- Markdown paragraphs are not wrapped.

## Known mistakes

- A module named `Protocol` replaces Elixir's own. Put things under it, such as `Protocol.Codec`.
- `git init` copies the machine's Git templates, which can be links to a developer's real files. Always pass `--template=`, in the code and in tests.
- `mix format` skips files that it formatted before. Use `mix format --force` before a commit.
- The Kubernetes provider for Terraform writes `runAsNonRoot: false` on a container unless it is set there, even if the pod sets it.
- GitHub takes a runner's token for the App itself. It can merge any pull request whose latest commit has a passing `pumphouse/ready` check, so report that check only right before a merge.
- GitHub's API can answer with a branch's old commit for a moment after a push.
- `System.cmd` treats an empty environment value as unset.
- Killing a linked process also kills the caller. Unlink it first.
- The template formatter adds spaces inside `<pre>`. Build HTML that depends on spaces in code.
- The environment variables that list Git settings must all have values, or Git refuses to start.
- Cloudflare shows its own page in place of a response with status 502 or 504. Use 503 for a page that people should see.
- The router reads a new table up to a minute after the controller writes it, so the old routes have to make sense until then.
- GitHub lists a CI run as in progress for a few seconds after its last job has reported, and refuses to run it again until it ends.
