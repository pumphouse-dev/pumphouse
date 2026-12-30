defmodule Pumphouse.CI do
  @moduledoc "Accepts CI results, but only from the shared workflow at the accepted version and the project's own repo."
  alias Pumphouse.Changes.Change
  alias Pumphouse.CI.Result
  alias Pumphouse.{Changes, Config, Events, History, Previews, Repo}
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

  @doc "Records a result. Only a result for a change is acted on until projects have releases."
  def record(%Project{} = project, change, %CiResult{} = result, run_id)
      when is_integer(run_id) do
    fields = [
      state: if(CiResult.passed?(result), do: :passed, else: :failed),
      check: result.check,
      image: result.image,
      publish: result.publish,
      digest: result.digest,
      github_run_id: run_id,
      change_id: change && change.id
    ]

    {:ok, _} = Repo.transact(fn -> {:ok, store(project.id, change, result.commit, fields)} end)
    if change, do: Events.change_changed(project.id, change.id)
    :ok
  end

  @doc "Notes what GitHub says about a CI run. A run that ends without reporting counts as failed."
  def seen(%Change{} = change, commit, %{id: run_id, completed: completed}) do
    case Repo.get_by(Result, project_id: change.project_id, commit: commit) do
      # A rerun has the same ID, and its result replaces this one when it reports.
      %Result{state: state} when state in [:passed, :failed] -> :ok
      %Result{state: :unreported, github_run_id: ^run_id} when completed -> :ok
      _ -> record_seen(change, commit, run_id, if(completed, do: :unreported, else: :running))
    end
  end

  defp record_seen(change, commit, run_id, state) do
    {:ok, _} =
      Repo.transact(fn ->
        {:ok,
         store(change.project_id, change, commit,
           state: state,
           github_run_id: run_id,
           change_id: change.id
         )}
      end)

    Events.change_changed(change.project_id, change.id)
    :ok
  end

  defp store(project_id, change, commit, fields) do
    result =
      Repo.insert!(struct!(Result, [project_id: project_id, commit: commit] ++ fields),
        on_conflict: [set: [updated_at: DateTime.utc_now()] ++ fields],
        conflict_target: [:project_id, :commit]
      )

    if change do
      if fields[:state] in [:failed, :unreported],
        do: History.add(project_id, "CI failed", change_id: change.id, commit: commit)

      change = Repo.get!(Change, change.id)
      Previews.refresh(change)
      if fields[:digest], do: Previews.published_late(change)
      Changes.advance(change)
    end

    result
  end

  def result(%Change{project_id: project_id, head_commit: commit}) when is_binary(commit) do
    Repo.get_by(Result, project_id: project_id, commit: commit)
  end

  def result(%Change{}), do: nil
end
