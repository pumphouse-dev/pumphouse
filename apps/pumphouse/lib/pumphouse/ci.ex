defmodule Pumphouse.CI do
  @moduledoc "Accepts CI results, but only from the shared workflow at the accepted version and the project's own repo."
  import Ecto.Query
  import Pumphouse.Accounts.Actor, only: [is_developer: 1]
  alias Pumphouse.Accounts.Actor
  alias Pumphouse.Changes.{Change, Failure}
  alias Pumphouse.CI.{ReadLog, Result}
  alias Pumphouse.{Changes, Config, Events, GitHub, History, Previews, Projects, Releases, Repo}
  alias Pumphouse.Projects.Project
  alias Protocol.CiResult

  @doc "Checks what a CI job's identity token says about where it ran."
  def authorize(claims, %Project{github_repo_id: repo_id}, branch, commit)
      when is_map(claims) and is_integer(repo_id) and is_binary(branch) and is_binary(commit) do
    expected = %{
      "repository_id" => Integer.to_string(repo_id),
      "job_workflow_ref" => Config.workflow_ref(Config.get()),
      "job_workflow_sha" => Config.get().accepted_workflow,
      "event_name" => "push",
      "ref" => "refs/heads/" <> branch,
      "sha" => commit
    }

    case Enum.find(expected, fn {claim, value} -> claims[claim] != value end) do
      nil -> :ok
      {claim, _value} -> {:error, "the token's #{claim} is not accepted"}
    end
  end

  def authorize(_claims, %Project{}, _branch, _commit), do: {:error, "the project has no repo"}

  @doc "Records a result, and goes on with the change or the release that it belongs to. A result from `main` has no change."
  def record(%Project{} = project, change, %CiResult{} = result, run_id)
      when is_integer(run_id) do
    fields = [
      state: if(CiResult.passed?(result), do: :passed, else: :failed),
      check: result.check,
      image: result.image,
      publish: result.publish,
      digest: result.digest,
      error: headline(result),
      github_run_id: run_id,
      change_id: change && change.id
    ]

    {:ok, _} = Repo.transact(fn -> {:ok, store(project.id, change, result.commit, fields)} end)
    changed(project.id, change)
  end

  defp changed(project_id, nil), do: Events.project_changed(project_id)
  defp changed(project_id, %Change{id: id}), do: Events.change_changed(project_id, id)

  defp headline(%CiResult{} = result) do
    cond do
      CiResult.passed?(result) -> nil
      result.check != :success -> "One of the project's own commands failed in CI."
      result.image != :success -> "The image did not build, or did not become healthy in CI."
      true -> "The image could not be published."
    end
  end

  @doc "Notes what GitHub says about a CI run. A run that ends without reporting counts as failed."
  def seen(%Project{id: project_id}, change, commit, %{} = run) do
    %{id: run_id, attempt: attempt, completed: completed} = run

    case Repo.get_by(Result, project_id: project_id, commit: commit) do
      # Right after a rerun was asked for, GitHub can still describe the attempt before it.
      %Result{github_run_id: ^run_id, attempt: expected}
      when is_integer(expected) and attempt < expected ->
        :ok

      # A rerun has the same ID, and its result replaces this one when it reports.
      %Result{state: state} when state in [:passed, :failed] ->
        :ok

      %Result{state: :unreported, github_run_id: ^run_id} when completed ->
        :ok

      _ ->
        state = if completed, do: :unreported, else: :running
        record_seen(project_id, change, commit, run, state)
    end
  end

  defp record_seen(project_id, change, commit, run, state) do
    {:ok, _} =
      Repo.transact(fn -> {:ok, store_seen(project_id, change, commit, run, state)} end)

    changed(project_id, change)
  end

  defp store_seen(project_id, change, commit, %{id: run_id, attempt: attempt}, state) do
    store(project_id, change, commit,
      state: state,
      error: if(state == :unreported, do: "CI ended without reporting a result."),
      github_run_id: run_id,
      attempt: attempt,
      change_id: change && change.id
    )
  end

  @doc "Notes that CI is building a release's commit again. `Pumphouse.Releases` calls this in its own transaction."
  def record_running(project_id, commit, %{id: _, attempt: _} = run)
      when is_integer(project_id) and is_binary(commit),
      do: store_seen(project_id, nil, commit, run, :running)

  defp store(project_id, change, commit, fields) do
    result =
      Repo.insert!(struct!(Result, [project_id: project_id, commit: commit] ++ fields),
        on_conflict: [set: [updated_at: DateTime.utc_now()] ++ fields],
        conflict_target: [:project_id, :commit]
      )

    if change do
      if change.state == :open and fields[:state] in [:failed, :unreported] do
        History.add(project_id, "CI failed", change_id: change.id, commit: commit)
        Oban.insert!(ReadLog.new(%{result_id: result.id}))
      end

      change = Repo.get!(Change, change.id)
      Previews.refresh(change)
      if fields[:digest], do: Previews.published_late(change)
      Changes.advance(change)
    else
      result = Repo.get!(Result, result.id)

      if result.state in [:failed, :unreported] and Releases.awaited?(project_id, commit),
        do: Oban.insert!(ReadLog.new(%{result_id: result.id}))

      Releases.ci_finished(result)
    end

    result
  end

  @doc "Adds the output of a failure, unless the commit has another result by now."
  def failed_because(%Result{} = result, log) when is_binary(log) do
    query =
      from r in Result,
        where:
          r.id == ^result.id and r.state == ^result.state and r.updated_at == ^result.updated_at

    Repo.update_all(query, set: [error: String.trim("#{headline_of(result)}\n\n#{log}")])
    changed(result.project_id, result.change_id && Repo.get!(Change, result.change_id))
  end

  defp headline_of(%Result{error: error}), do: (error || "") |> String.split("\n\n") |> hd()

  @doc "Runs CI again for the change's latest commit, for a failure that the change did not cause."
  def rerun(%Actor{role: role, person: person}, %Change{state: :open} = change)
      when is_developer(role) do
    repo = Projects.repo(Repo.get!(Project, change.project_id))

    with %Failure{commit: commit} <- Failure.of(change),
         {:ok, %{id: id, attempt: attempt, completed: true}} <- GitHub.ci_run(repo, commit),
         :ok <- GitHub.rerun(repo, id) do
      record_seen(change.project_id, change, commit, %{id: id, attempt: attempt + 1}, :running)

      History.add(change.project_id, "Ran CI again",
        change_id: change.id,
        person_id: person.id,
        commit: commit
      )

      :ok
    else
      nil -> {:error, "Nothing has failed that could run again."}
      {:ok, nil} -> {:error, "GitHub no longer has this CI run."}
      {:ok, %{completed: false}} -> {:error, "CI is already running."}
      {:error, reason} -> {:error, reason}
    end
  end

  def rerun(%Actor{role: role}, %Change{} = change) when is_developer(role),
    do: {:error, Change.refusal(change)}

  def rerun(%Actor{}, %Change{}), do: {:error, :forbidden}

  def result(%Change{project_id: project_id, head_commit: commit}) when is_binary(commit) do
    Repo.get_by(Result, project_id: project_id, commit: commit)
  end

  def result(%Change{}), do: nil
end
