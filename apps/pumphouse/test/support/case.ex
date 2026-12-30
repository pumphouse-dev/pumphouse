defmodule Pumphouse.Case do
  @moduledoc "Gives each test an empty database and an empty GitHub, with shortcuts for the usual people and projects."
  use ExUnit.CaseTemplate
  import Ecto.Query
  import Phoenix.ConnTest
  import Plug.Conn
  alias Pumphouse.Accounts.{Actor, Person}
  alias Pumphouse.{Accounts, Changes, Cluster, GitHub, Projects, Repo, Runs}
  alias Pumphouse.Keys.Fake, as: Keys

  using do
    quote do
      import Ecto.Query
      import Phoenix.ConnTest
      import Phoenix.LiveViewTest
      import Plug.Conn
      import Pumphouse.Case
      use Oban.Testing, repo: Pumphouse.Repo
      alias Pumphouse.GitHub.Fake
      alias Pumphouse.Keys.Fake, as: Keys
      alias Pumphouse.Repo
      @endpoint PumphouseWeb.Endpoint
    end
  end

  setup tags do
    owner = Ecto.Adapters.SQL.Sandbox.start_owner!(Repo, shared: true, ownership_timeout: 120_000)
    config = Pumphouse.Config.get()

    on_exit(fn ->
      Pumphouse.Config.put(config)
      Ecto.Adapters.SQL.Sandbox.stop_owner(owner)
    end)

    GitHub.Fake.reset()
    :ets.delete_all_objects(Pumphouse.RateLimit)
    {:ok, Map.take(tags, [])}
  end

  def person(id \\ 1, username \\ "owner") do
    Repo.insert!(%Person{github_id: id, username: username},
      on_conflict: [set: [username: username]],
      conflict_target: :github_id,
      returning: true
    )
  end

  def actor(role \\ :owner) do
    case role do
      :owner -> %Actor{role: :owner, session: nil, person: person()}
      :developer -> %Actor{role: :developer, session: nil, person: person(2, "dev")}
      :viewer -> %Actor{role: :viewer, session: nil}
    end
  end

  @doc "A connection that came through the Worker."
  def visit,
    do:
      build_conn()
      |> put_req_header("x-pumphouse-worker", "worker-secret")
      |> put_req_header("origin", "http://localhost:4102")

  def viewer do
    {token, session} = Accounts.start_viewer_session()

    init_test_session(visit(), %{"token" => token, live_socket_id: Accounts.socket_id(session.id)})
  end

  def signed_in(id \\ 1, username \\ "owner") do
    {:ok, {token, session}} = sign_in(id, username)

    init_test_session(visit(), %{"token" => token, live_socket_id: Accounts.socket_id(session.id)})
  end

  @doc "A browser whose person the owner has invited."
  def developer(id \\ 2, username \\ "dev") do
    GitHub.Fake.set_user(username, id)
    {:ok, _invitation} = Accounts.invite(actor(), username)
    signed_in(id, username)
  end

  @doc "A browser whose person was invited and then lost the invitation."
  def revoked(id \\ 3, username \\ "former") do
    developer(id, username)
    invitation = Enum.find(Accounts.invitations(), &(&1.github_id == id))
    :ok = Accounts.revoke(actor(), invitation)
    signed_in(id, username)
  end

  def sign_in(id, username) do
    {_url, state} = Accounts.start_sign_in()
    Accounts.finish_sign_in(state, state, "#{id}:#{username}")
  end

  def drain, do: Oban.drain_queue(queue: :default, with_scheduled: true, with_safety: false)

  @doc "A project that has been created all the way."
  def project(name \\ "shop") do
    {:ok, _creating} = Projects.create(actor(), name)
    run_jobs()
    report(projects: [%{name: name, repo_id: Projects.get(name).github_repo_id, state: "ready"}])
    run_jobs()
    project = Projects.get(name)
    :active = project.state
    project
  end

  @doc "Runs jobs once, including those that wait or retry."
  def run_jobs do
    Repo.update_all(from(j in Oban.Job, where: j.state in ["scheduled", "retryable"]),
      set: [state: "available", scheduled_at: DateTime.utc_now()]
    )

    Oban.drain_queue(queue: :default)
  end

  def change(project, request \\ "Add a page") do
    {:ok, change} = Changes.create(actor(), project, request)
    reload(change)
  end

  def reload(change) do
    project = Repo.get!(Pumphouse.Projects.Project, change.project_id)
    Changes.get(project, Pumphouse.Changes.Change.label(change))
  end

  def gate(change, name), do: Map.fetch!(Changes.gates(change), name)

  def report(fields) do
    data =
      Map.merge(
        %{"projects" => [], "previews" => [], "sites" => [], "runs" => []},
        Map.new(fields, fn {k, v} -> {Atom.to_string(k), Enum.map(v, &string_keys/1)} end)
      )

    {:ok, report} = Protocol.Codec.decode(Protocol.ClusterReport, data)
    Cluster.report(report)
  end

  defp string_keys(map), do: Map.new(map, fn {k, v} -> {Atom.to_string(k), v} end)

  @doc "Starts a change's queued run and gives it a token, as the scheduler and controller would."
  def start_run(change) do
    Runs.start_queued()
    run = Runs.active(change)

    %{tokens: [%{token: token}]} =
      report(
        runs: [
          %{
            id: run.id,
            sandbox: if(Runs.Run.sandbox?(run), do: "ready", else: "none"),
            runner: "missing"
          }
        ]
      )

    {:ok, run} = Runs.authenticate(token)
    {run, token}
  end

  @doc "Ends a run with a report, as its runner would."
  def run_ends(run, fields \\ []) do
    fields = Keyword.merge([state: :finished, events: [], costs: []], fields)
    Runs.update(run, struct!(Protocol.RunUpdate, fields))
  end

  @doc "Does a change's rebase or conflict fix, and edits files along the way."
  def rebase_finishes(change, files \\ %{}) do
    {run, _token} = start_run(change)
    true = run.stage in [:rebase, :conflicts]
    {:ok, _described} = Runs.describe(run, true)

    commit =
      GitHub.Fake.rebase(
        repo_id(change),
        Pumphouse.Changes.Change.branch(change),
        files
      )

    :ok = run_ends(run, pushed: commit)
    reload(change)
  end

  @doc "A change whose code is written and whose pull request is open, so its review is queued."
  def change_with_pull(project, files \\ %{"app.py" => "mine"}) do
    change = project |> change_at(:code) |> agent_finishes(files)
    run_jobs()
    reload(change)
  end

  @doc "Reports that CI passed for a change's latest commit, and that its preview is healthy."
  def ci_passes(change) do
    change = reload(change)
    digest = "sha256:" <> Base.encode16(:crypto.hash(:sha256, change.head_commit), case: :lower)

    :ok =
      Pumphouse.CI.record(
        change.project,
        change,
        %Protocol.CiResult{
          commit: change.head_commit,
          check: :success,
          image: :success,
          publish: :success,
          digest: digest
        },
        77
      )

    report(
      previews: [
        %{
          project: change.project.name,
          change: Pumphouse.Changes.Change.label(change),
          digest: digest,
          state: "healthy"
        }
      ]
    )

    reload(change)
  end

  @doc "Reports that one of the project's commands failed in CI for the change's latest commit."
  def ci_fails(change, run_id \\ 77) do
    change = reload(change)

    result = %Protocol.CiResult{
      commit: change.head_commit,
      check: :failure,
      image: :skipped,
      publish: :skipped
    }

    :ok = Pumphouse.CI.record(change.project, change, result, run_id)
    reload(change)
  end

  @doc "Completes the change's active review. Each finding is a severity, or a severity and a path."
  def review_finishes(change, findings \\ []) do
    {run, _token} = start_run(change)
    :review = run.stage

    findings =
      for finding <- findings do
        {severity, path} = if is_atom(finding), do: {finding, "app.py"}, else: finding

        %Protocol.Finding{
          severity: severity,
          path: path,
          line: 1,
          summary: "A #{severity} problem",
          detail: "What goes wrong"
        }
      end

    :ok = run_ends(run, findings: findings)
    reload(change)
  end

  @doc "Decides on the change's last two gates, once its checks have passed."
  def approve_all(change) do
    change = reload(change)

    for gate <- [:test, :pull_request],
        do: {:ok, :approved} = Changes.approve(actor(), change, gate, change.head_commit)

    reload(change)
  end

  @doc "Someone else's work lands on main."
  def main_moves(change, files \\ %{"other.py" => "new"}),
    do: GitHub.Fake.push(repo_id(change), "main", files)

  defp repo_id(change),
    do: Repo.get!(Pumphouse.Projects.Project, change.project_id).github_repo_id

  @doc "Pushes files as the agent and ends its run."
  def agent_finishes(change, files) do
    {run, _token} = start_run(change)
    {:ok, _described} = Runs.describe(run, true)
    project = Repo.get!(Pumphouse.Projects.Project, change.project_id)

    commit =
      GitHub.Fake.push(project.github_repo_id, Pumphouse.Changes.Change.branch(change), files)

    :ok =
      Runs.update(run, %Protocol.RunUpdate{
        state: :finished,
        events: [],
        costs: [],
        pushed: commit
      })

    reload(change)
  end

  @doc "Takes a change up to the given stage, with everything before it approved."
  def change_at(project, stage) do
    change = change(project)
    path = "changes/#{Pumphouse.Changes.Change.label(change)}"

    Enum.reduce_while([:intent, :spec, :build], change, fn
      ^stage, change ->
        {:halt, change}

      done, change ->
        change =
          agent_finishes(change, %{
            "#{path}/#{done}.md" => "# #{done}\n\n## Files\n\n- `app.py`\n"
          })

        {:ok, :approved} = Changes.approve(actor(), change, done, change.head_commit)
        {:cont, reload(change)}
    end)
  end

  @doc "Takes a new change all the way into main."
  def merge_change(project, files) do
    change = change(project, "Edit " <> Enum.join(Map.keys(files), ", "))
    path = "changes/#{Pumphouse.Changes.Change.label(change)}"

    change =
      Enum.reduce([:intent, :spec, :build], change, fn stage, change ->
        text = "# #{stage}\n\n## Files\n\n- `#{files |> Map.keys() |> hd()}`\n"
        change = agent_finishes(change, %{"#{path}/#{stage}.md" => text})
        {:ok, :approved} = Changes.approve(actor(), change, stage, change.head_commit)
        reload(change)
      end)

    change = agent_finishes(change, files)
    run_jobs()
    change |> ci_passes() |> review_finishes() |> approve_all()
    run_jobs()
    change = reload(change)
    :merged = change.state
    change
  end

  @doc "The image that CI publishes for a commit in these tests."
  def digest(commit),
    do: "sha256:" <> Base.encode16(:crypto.hash(:sha256, commit), case: :lower)

  @doc "Reports how CI ended for a release's commit, or for any other commit on main."
  def main_ends(project, commit, check \\ :success, run_id \\ 90) do
    other = if check == :success, do: :success, else: :skipped

    result = %Protocol.CiResult{
      commit: commit,
      check: check,
      image: other,
      publish: other,
      digest: if(check == :success, do: digest(commit))
    }

    :ok = Pumphouse.CI.record(project, nil, result, run_id)
  end

  @doc "Reports how a site's current deployment is doing, as the controller would."
  def site_is(project, kind, state, error \\ nil) do
    %{deployment_id: id} = Pumphouse.Releases.environment(project, kind)

    report(
      sites: [
        %{
          project: project.name,
          environment: Atom.to_string(kind),
          deployment: id,
          state: Atom.to_string(state),
          error: error
        }
      ]
    )
  end

  @doc "Takes the project's newest release to staging, where it is healthy."
  def reaches_staging(project) do
    main_ends(project, Pumphouse.Releases.newest(project.id).commit)
    site_is(project, :staging, :healthy)
    Pumphouse.Releases.newest(project.id)
  end

  @doc "A project whose first release is live."
  def live_project(name \\ "shop") do
    project = project(name)
    reaches_staging(project)
    site_is(project, :production, :healthy)
    :live = Pumphouse.Releases.newest(project.id).state
    project
  end

  @doc "Approves the newest release, and reports that production is healthy with it."
  def goes_live(project) do
    release = Pumphouse.Releases.newest(project.id)
    list = release |> Pumphouse.Releases.change_list() |> Pumphouse.Releases.label()
    :ok = Pumphouse.Releases.approve(actor(), release, list)
    site_is(project, :production, :healthy)
    Repo.reload!(release)
  end

  def json(token),
    do:
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> put_req_header("authorization", "Bearer #{token}")

  def ci_token(project, branch, commit, claims \\ %{}) do
    Keys.issue(
      :ci,
      Map.merge(
        %{
          "repository_id" => "#{project.github_repo_id}",
          "ref" => "refs/heads/" <> branch,
          "sha" => commit
        },
        claims
      )
    )
  end
end
