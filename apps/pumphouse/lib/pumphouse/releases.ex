defmodule Pumphouse.Releases do
  @moduledoc """
  Releases, and their way through staging to production. Every change of a release's state goes
  through `Pumphouse.Releases.Transitions`.
  """
  import Ecto.Query
  import Pumphouse.Accounts.Actor, only: [is_developer: 1]
  alias Pumphouse.Accounts.Actor
  alias Pumphouse.Changes.Change
  alias Pumphouse.CI.Result
  alias Pumphouse.{CI, Config, Events, GitHub, History, Projects, Repo}
  alias Pumphouse.Projects.Project
  alias Pumphouse.Releases.{Deployment, Environment, Release, ReleaseChange, Sync, Transitions}
  alias Protocol.ClusterReport

  @kinds [:staging, :production]
  @running [:pending, :healthy, :failed]

  ## Reading

  def list(%Project{id: id}),
    do: Repo.all(from r in Release, where: r.project_id == ^id, order_by: [desc: r.number])

  def get(%Project{id: id} = project, text) when is_binary(text) do
    with {number, ""} when number in 1..999_999_999 <- Integer.parse(text),
         true <- Integer.to_string(number) == text,
         %Release{} = release <- Repo.get_by(Release, project_id: id, number: number) do
      %{release | project: project}
    else
      _ -> nil
    end
  end

  def newest(project_id) when is_integer(project_id) do
    Repo.one(
      from r in Release, where: r.project_id == ^project_id, order_by: [desc: r.number], limit: 1
    )
  end

  def live(project_id) when is_integer(project_id),
    do: Repo.get_by(Release, project_id: project_id, state: :live)

  @doc "The release that still waits for its image, or nil."
  def unbuilt(%Project{id: id}) do
    Repo.one(
      from r in Release, where: r.project_id == ^id and r.state == :building and is_nil(r.digest)
    )
  end

  @doc "The changes that a release contains and the release in production does not."
  def change_list(%Release{project_id: project_id, number: number}) do
    live =
      case live(project_id) do
        %Release{number: number} -> number
        nil -> 0
      end

    changes_between(project_id, live, number)
  end

  @doc "The changes that a release contains and the one before it does not."
  def own_changes(%Release{project_id: project_id, number: number}),
    do: changes_between(project_id, number - 1, number)

  @doc "The changes that leave production when this release takes the place of the live one."
  def changes_lost(%Release{project_id: project_id, number: number}) do
    case live(project_id) do
      %Release{number: live} -> changes_between(project_id, number, live)
      nil -> []
    end
  end

  defp changes_between(project_id, from, to) do
    Repo.all(
      from c in Change,
        join: l in ReleaseChange,
        on: l.change_id == c.id,
        join: r in Release,
        on: r.id == l.release_id,
        where: r.project_id == ^project_id and r.number > ^from and r.number <= ^to,
        order_by: r.number
    )
  end

  @doc "Names a change list in a way that can be compared later, so an approval counts only for this one."
  def label(changes) when is_list(changes), do: Enum.map_join(changes, ", ", &Change.label/1)

  @doc "The first release that contains a change, or nil."
  def containing(%Change{id: id}) do
    Repo.one(
      from r in Release,
        join: l in ReleaseChange,
        on: l.release_id == r.id,
        where: l.change_id == ^id
    )
  end

  def environment(%Project{id: id}, kind) when kind in @kinds do
    Repo.one(
      from e in Environment,
        where: e.project_id == ^id and e.kind == ^kind,
        preload: [deployment: :release]
    )
  end

  def deployments(%Project{id: id}, kind) when kind in @kinds do
    Repo.all(
      from d in Deployment,
        where: d.project_id == ^id and d.kind == ^kind,
        order_by: [desc: d.id],
        limit: 200,
        preload: [:release, :person]
    )
  end

  def deployments(%Release{id: id}) do
    Repo.all(
      from d in Deployment, where: d.release_id == ^id, order_by: [desc: d.id], preload: :person
    )
  end

  @doc "The deployment that is in progress, or nil."
  def deploying(project_id, kind) when is_integer(project_id) and kind in @kinds do
    query = [project_id: project_id, kind: kind, state: :running]
    Deployment |> Repo.get_by(query) |> Repo.preload(:release)
  end

  @doc "The release that was live just before the current one, or the reason why there is none."
  def rollback_target(%Project{id: id}) do
    case live(id) do
      nil ->
        {:error, "Nothing is in production yet."}

      %Release{id: live} ->
        query =
          from d in Deployment,
            where:
              d.project_id == ^id and d.kind == :production and d.state == :healthy and
                d.release_id != ^live,
            order_by: [desc: d.id],
            limit: 1,
            preload: :release

        case Repo.one(query) do
          nil ->
            {:error, "No other release has been live yet, so there is nothing to go back to."}

          %Deployment{release: release} ->
            {:ok, release}
        end
    end
  end

  @doc "How a failed release can be tried again, or the reason why it cannot."
  def retry_method(%Release{state: :failed, project_id: project_id} = release) do
    cond do
      deleting?(project_id) ->
        {:error, "The project is being deleted."}

      newest(project_id).id != release.id ->
        {:error, "Only the newest release can be tried again."}

      release.digest != nil or built_digest(release) != nil ->
        :deploy

      release.workflow_version != Config.get().accepted_workflow ->
        {:error,
         "This release cannot be built again, because the shared CI workflow has been upgraded since. The next change that merges creates a new release."}

      true ->
        :rebuild
    end
  end

  def retry_method(%Release{}), do: {:error, "Only a release that failed can be tried again."}

  defp built_digest(release) do
    with %Result{state: :passed, digest: digest} <- result(release), do: digest, else: (_ -> nil)
  end

  @doc "The CI result of a release's commit, or nil."
  def result(%Release{project_id: id, commit: commit}),
    do: Repo.get_by(Result, project_id: id, commit: commit)

  ## Creating and building

  @doc """
  Creates the next release for a commit on `main`. The caller runs this in the transaction that
  records why the commit is there, so neither can exist without the other.
  """
  def create(%Project{id: id}, commit, health_path, change)
      when is_binary(commit) and is_binary(health_path) do
    case newest(id) do
      %Release{state: state} = older when state in [:building, :waiting] -> give_way(older)
      _ -> :ok
    end

    {1, [{next, version}]} =
      Repo.update_all(
        from(p in Project, where: p.id == ^id, select: {p.next_release, p.workflow_version}),
        inc: [next_release: 1]
      )

    {:ok, state} = Transitions.next(nil, :created)

    release =
      Repo.insert!(%Release{
        project_id: id,
        number: next - 1,
        commit: commit,
        state: state,
        health_path: health_path,
        workflow_version: version
      })

    if change, do: Repo.insert!(%ReleaseChange{release_id: release.id, change_id: change.id})
    history(release, "Created release #{release.number}", commit: commit)

    # CI can finish before the merge is recorded.
    if result = result(release), do: ci_finished(result)
    release
  end

  # A production deployment that has already been approved goes on.
  defp give_way(%Release{state: :waiting} = release),
    do: transition(release, :newer_created, [])

  defp give_way(%Release{state: :building} = release) do
    reason = "A newer release was created before this one was ready."

    case deploying(release.project_id, :staging) do
      nil -> :ok
      %Deployment{} = deployment -> end_deployment(deployment, :failed, reason)
    end

    transition(release, :newer_created, failure: :superseded, error: reason)
  end

  @doc "Goes on with the release that a CI result belongs to. A commit without a release changes nothing."
  def ci_finished(%Result{project_id: id, commit: commit} = result) do
    release = Repo.get_by(Release, project_id: id, commit: commit)

    case {release, result} do
      {%Release{state: :building, digest: nil}, %Result{state: :passed, digest: digest}} ->
        Repo.update_all(from(r in Release, where: r.id == ^release.id), set: [digest: digest])
        deploy(%{release | digest: digest}, :staging, :automatic, nil)

      {%Release{state: :building, digest: nil}, %Result{state: state, error: error}}
      when state in [:failed, :unreported] ->
        release
        |> transition(:build_failed, failure: :build, error: error)
        |> history("The build of release #{release.number} failed", commit: commit)

      _ ->
        :ok
    end

    :ok
  end

  @doc "Whether a commit has a release that its CI result can still help or explain."
  def awaited?(project_id, commit) when is_integer(project_id) and is_binary(commit) do
    Repo.exists?(from r in Release, where: r.project_id == ^project_id and r.commit == ^commit)
  end

  @doc "Tries the newest release again after its build or its staging deployment failed."
  def retry(%Actor{role: role, person: person}, %Release{id: id} = release)
      when is_developer(role) do
    method = retry_method(Repo.get!(Release, id))

    with {:ok, run} <- run_ci(method, release),
         {:ok, _} <-
           Repo.transact(fn -> retry(Repo.get!(Release, id), person, method, run) end) do
      changed(release.project_id)
    end
  end

  def retry(%Actor{}, %Release{}), do: {:error, :forbidden}

  defp retry(release, person, method, run) do
    if retry_method(release) == method do
      release = transition(release, :retried, failure: nil, error: nil)
      history(release, "Tried release #{release.number} again", person_id: person.id)

      case method do
        :deploy ->
          digest = release.digest || built_digest(release)
          Repo.update_all(from(r in Release, where: r.id == ^release.id), set: [digest: digest])
          deploy(%{release | digest: digest}, :staging, :retry, person)

        :rebuild ->
          CI.record_running(release.project_id, release.commit, run)
          enqueue_sync(release.project_id)
      end

      {:ok, release}
    else
      {:error, "Something else has happened to this release. Look at it again."}
    end
  end

  defp run_ci(:deploy, _release), do: {:ok, nil}
  defp run_ci({:error, reason}, _release), do: {:error, reason}

  defp run_ci(:rebuild, release) do
    repo = Projects.repo(Repo.get!(Project, release.project_id))

    case GitHub.ci_run(repo, release.commit) do
      {:ok, %{completed: false} = run} ->
        if ending?(result(release), run),
          do: {:error, "GitHub is still ending the CI run that failed. Try again in a moment."},
          else: {:ok, run}

      {:ok, %{id: id, attempt: attempt} = run} ->
        with :ok <- GitHub.rerun(repo, id), do: {:ok, %{run | attempt: attempt + 1}}

      {:ok, nil} ->
        {:error, "GitHub no longer has this CI run."}

      {:error, reason} ->
        {:error, to_string(reason)}
    end
  end

  # A run reports its result a few seconds before it ends, and GitHub cannot repeat it until then.
  defp ending?(%Result{state: :failed, github_run_id: id, attempt: last}, %{id: id, attempt: now}),
       do: last == nil or now <= last

  defp ending?(_result, _run), do: false

  def enqueue_sync(project_id) when is_integer(project_id),
    do: Oban.insert!(Sync.new(%{project_id: project_id}))

  @doc "Checks the CI of every release that is still building, because GitHub does not resend events."
  def sync_all do
    query =
      from r in Release,
        where: r.state == :building and is_nil(r.digest),
        select: r.project_id,
        distinct: true

    for id <- Repo.all(query), do: enqueue_sync(id)
    :ok
  end

  ## Production

  @doc "Deploys a waiting release to production, if its change list is still the one that the person saw."
  def approve(%Actor{role: role, person: person}, %Release{id: id} = release, seen)
      when is_developer(role) and is_binary(seen) do
    result =
      Repo.transact(fn ->
        release = Repo.get!(Release, id)
        list = label(change_list(release))

        cond do
          release.state != :waiting ->
            {:error, "Only the newest release that passed staging can be approved."}

          busy = busy(release.project_id) ->
            {:error, busy}

          list != seen ->
            {:error, "The list of changes is different now. Read it again before you approve."}

          true ->
            history(release, "Approved release #{release.number} for production",
              person_id: person.id,
              commit: release.commit,
              detail: if(list != "", do: "Changes: #{list}")
            )

            {:ok, deploy(release, :production, :approval, person, list)}
        end
      end)

    with {:ok, _deployment} <- result, do: changed(release.project_id)
  end

  def approve(%Actor{}, %Release{}, _seen), do: {:error, :forbidden}

  @doc "Goes back to the release that was live before the current one. The number is the one that the person saw."
  def rollback(%Actor{role: role, person: person}, %Project{id: id} = project, seen)
      when is_developer(role) and is_integer(seen) do
    result =
      Repo.transact(fn ->
        with {:busy, nil} <- {:busy, busy(id)},
             {:ok, %Release{number: ^seen} = release} <- rollback_target(project) do
          lost = label(changes_lost(release))

          history(release, "Started a rollback to release #{release.number}",
            person_id: person.id,
            commit: release.commit,
            detail: if(lost != "", do: "Changes that leave production: #{lost}")
          )

          {:ok, deploy(release, :production, :rollback, person)}
        else
          {:busy, reason} -> {:error, reason}
          {:ok, %Release{}} -> {:error, "Production has changed. Look at it again first."}
          {:error, reason} -> {:error, reason}
        end
      end)

    with {:ok, _deployment} <- result, do: changed(id)
  end

  def rollback(%Actor{}, %Project{}, _seen), do: {:error, :forbidden}

  @doc "Why nothing else can go to production right now, or nil."
  def busy(project_id) when is_integer(project_id) do
    case deploying(project_id, :production) do
      %Deployment{release: %Release{number: number}} ->
        "Release #{number} is being deployed to production. Wait until that ends."

      nil ->
        if deleting?(project_id), do: "The project is being deleted."
    end
  end

  defp deleting?(project_id),
    do: Repo.exists?(from p in Project, where: p.id == ^project_id and p.state == :deleting)

  ## Deploying

  defp deploy(%Release{} = release, kind, cause, person, list \\ nil)
       when kind in @kinds and is_binary(release.digest) do
    deployment =
      Repo.insert!(%Deployment{
        project_id: release.project_id,
        release_id: release.id,
        person_id: person && person.id,
        kind: kind,
        cause: cause,
        state: :running,
        change_list: list
      })

    run(release.project_id, kind, %{deployment | release: release})
    deployment
  end

  # Records what should run. The controller does the rest.
  defp run(project_id, kind, deployment) do
    fields = [
      deployment_id: deployment && deployment.id,
      digest: deployment && deployment.release.digest,
      health_path: deployment && deployment.release.health_path,
      state: if(deployment, do: :pending, else: :failed),
      error: nil,
      asleep: false,
      woken_at: DateTime.utc_now()
    ]

    Repo.insert!(struct!(Environment, [project_id: project_id, kind: kind] ++ fields),
      on_conflict: [set: fields],
      conflict_target:
        {:unsafe_fragment, "(project_id, kind) WHERE kind IN ('staging', 'production')"}
    )
  end

  # A deployment that failed leaves the site as it was before.
  defp end_deployment(%Deployment{} = deployment, state, error)
       when state in [:healthy, :failed] do
    fields = [state: state, error: error, ended_at: DateTime.utc_now()]
    Repo.update_all(from(d in Deployment, where: d.id == ^deployment.id), set: fields)

    if state == :failed do
      query =
        from d in Deployment,
          where:
            d.project_id == ^deployment.project_id and d.kind == ^deployment.kind and
              d.state == :healthy,
          order_by: [desc: d.id],
          limit: 1,
          preload: :release

      run(deployment.project_id, deployment.kind, Repo.one(query))
    end
  end

  @doc "Records what the controller says about a site, and goes on with its release if a deployment ended."
  def reported(%ClusterReport.Site{state: :asleep}), do: :ok

  def reported(%ClusterReport.Site{deployment: id, environment: kind} = report) do
    query =
      from e in Environment,
        join: p in assoc(e, :project),
        join: d in assoc(e, :deployment),
        where:
          d.id == ^id and e.kind == ^kind and p.name == ^report.project and p.state != :deleting and
            not e.asleep,
        preload: [deployment: {d, :release}]

    {:ok, project_id} =
      Repo.transact(fn ->
        case Repo.one(query) do
          %Environment{} = site ->
            fresh? = {site.state, site.error} != {report.state, report.error}

            if fresh?,
              do:
                Repo.update_all(from(e in Environment, where: e.id == ^site.id),
                  set: [state: report.state, error: report.error]
                )

            ended? = site.deployment.state == :running and report.state in [:healthy, :failed]
            if ended?, do: deployed(site.deployment, report.state, report.error)
            {:ok, if(fresh? or ended?, do: site.project_id)}

          nil ->
            {:ok, nil}
        end
      end)

    if project_id, do: changed(project_id)
    :ok
  end

  defp deployed(%Deployment{kind: :staging, release: release} = deployment, :healthy, _error) do
    end_deployment(deployment, :healthy, nil)

    release =
      release
      |> transition(:staging_healthy, [])
      |> history("Release #{release.number} is healthy in staging")

    # The starter project has nothing to approve. The first release of a project from before there
    # were releases contains a change, so it waits like any other.
    if release.number == 1 and own_changes(release) == [],
      do: deploy(release, :production, :automatic, nil)
  end

  defp deployed(%Deployment{kind: :staging, release: release} = deployment, :failed, error) do
    end_deployment(deployment, :failed, error)

    release
    |> transition(:staging_failed, failure: :staging, error: error)
    |> history("Release #{release.number} failed in staging", detail: error)
  end

  defp deployed(%Deployment{kind: :production, release: release} = deployment, :healthy, _error) do
    end_deployment(deployment, :healthy, nil)
    if live = live(release.project_id), do: transition(live, :replaced, [])

    release
    |> transition(:production_healthy, [])
    |> history("Release #{release.number} went live", commit: release.commit)
  end

  defp deployed(%Deployment{kind: :production, release: release} = deployment, :failed, error) do
    end_deployment(deployment, :failed, error)
    history(release, "Release #{release.number} failed to go live", detail: error)
  end

  @doc """
  Counts every build and deployment that has not finished as failed, because the app was offline.
  What the sites were like before that is out of date as well.
  """
  def came_back do
    reason = "Pumphouse was taken offline before this finished."

    {:ok, _} =
      Repo.transact(fn ->
        for release <-
              Repo.all(from r in Release, where: r.state == :building and is_nil(r.digest)) do
          release
          |> transition(:build_failed, failure: :build, error: reason)
          |> history("The build of release #{release.number} failed", detail: reason)
        end

        running = from d in Deployment, where: d.state == :running, preload: :release
        for deployment <- Repo.all(running), do: deployed(deployment, :failed, reason)

        Repo.update_all(
          from(e in Environment,
            where: e.state in @running and not is_nil(e.digest) and not e.asleep
          ),
          set: [state: :pending]
        )

        {:ok, nil}
      end)

    for id <- Repo.all(from p in Project, select: p.id), do: Events.project_changed(id)
    :ok
  end

  defp transition(%Release{id: id, state: state} = release, event, fields) do
    {:ok, next} = Transitions.next(state, event)

    {1, _} =
      Repo.update_all(from(r in Release, where: r.id == ^id and r.state == ^state),
        set: [state: next] ++ fields
      )

    struct!(release, [state: next] ++ fields)
  end

  defp history(%Release{} = release, action, options \\ []) do
    History.add(release.project_id, action, [release_id: release.id] ++ options)
    release
  end

  defp changed(project_id) do
    Events.project_changed(project_id)
    :ok
  end
end
