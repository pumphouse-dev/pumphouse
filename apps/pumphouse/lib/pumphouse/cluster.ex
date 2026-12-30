defmodule Pumphouse.Cluster do
  @moduledoc "What should be running in the cluster, and what the controller says is running."
  import Ecto.Query
  alias Pumphouse.Changes.Change
  alias Pumphouse.{Changes, Events, Repo, Runs}
  alias Pumphouse.Projects.Project
  alias Pumphouse.Releases.Environment
  alias Pumphouse.Runs.Run
  alias Protocol.{ClusterReport, ClusterState, RunTokens}

  @token_grace_seconds 60

  def desired do
    projects =
      Repo.all(
        from p in Project, where: not is_nil(p.github_repo_id), order_by: p.id, preload: :limits
      )

    previews =
      Repo.all(from e in Environment, where: e.kind == :preview, preload: :change)
      |> Enum.group_by(& &1.project_id)

    runs =
      Repo.all(
        from r in Run,
          where: r.state in [:starting, :running],
          order_by: r.id,
          preload: [:project, :change]
      )

    %ClusterState{
      projects: Enum.map(projects, &project(&1, Map.get(previews, &1.id, []))),
      runs:
        Enum.map(
          runs,
          &%ClusterState.Run{
            id: &1.id,
            project: &1.project.name,
            change: Change.label(&1.change),
            sandbox: Run.sandbox?(&1)
          }
        )
    }
  end

  defp project(%Project{} = project, previews) do
    running =
      if project.state == :deleting,
        do: [],
        else: Enum.filter(previews, &(&1.state in [:pending, :healthy, :failed]))

    %ClusterState.Project{
      name: project.name,
      repo_id: project.github_repo_id,
      deleting: project.state == :deleting,
      size: project.limits.site_size,
      previews:
        Enum.map(
          running,
          &%ClusterState.Preview{
            change: Change.label(&1.change),
            digest: &1.digest,
            health_path: &1.health_path
          }
        ),
      closed: for(%Environment{state: :removing} = e <- previews, do: Change.label(e.change))
    }
  end

  @doc "Records a report, and answers with the first tokens of runs that are ready for a runner."
  def report(%ClusterReport{} = report) do
    for project <- report.projects, do: project_reported(project)
    for preview <- report.previews, do: preview_reported(preview)
    %RunTokens{tokens: Enum.flat_map(report.runs, &run_reported/1)}
  end

  # The repo ID tells a project from an earlier one that had the same name.
  defp project_reported(%ClusterReport.Project{name: name, repo_id: repo_id} = report) do
    case Repo.get_by(Project, name: name, github_repo_id: repo_id) do
      %Project{state: :deleting, cluster_removed: false} = project
      when report.state == :removed ->
        save(project, cluster_removed: true, error: nil)

      %Project{state: :deleting} = project
      when report.error != project.error and report.error != nil ->
        save(project, error: report.error)

      %Project{state: :creating, cluster_ready: false} = project when report.state == :ready ->
        save(project, cluster_ready: true, error: nil)

      %Project{state: :creating, cluster_ready: false} = project
      when report.error != project.error ->
        save(project, error: report.error)

      _ ->
        :ok
    end
  end

  defp save(%Project{id: id}, fields) do
    Repo.update_all(from(p in Project, where: p.id == ^id), set: fields)
    Events.project_changed(id)
  end

  defp preview_reported(%ClusterReport.Preview{} = report) do
    query =
      from e in Environment,
        join: p in assoc(e, :project),
        join: c in assoc(e, :change),
        where:
          e.kind == :preview and p.name == ^report.project and
            c.number == ^String.to_integer(report.change),
        preload: [change: c]

    case {Repo.one(query), report} do
      {%Environment{state: :removing} = preview, %{state: :removed}} ->
        save_preview(preview, state: :removed, digest: nil, error: nil)

      {%Environment{state: state, digest: digest} = preview, %{state: reported, digest: digest}}
      when is_binary(digest) and state in [:pending, :healthy, :failed] and
             reported in [:pending, :healthy, :failed] ->
        if {state, preview.error} != {reported, report.error},
          do: save_preview(preview, state: reported, error: report.error)

      _ ->
        :ok
    end
  end

  defp save_preview(%Environment{} = preview, fields) do
    Repo.update_all(from(e in Environment, where: e.id == ^preview.id), set: fields)
    Changes.advance(preview.change)
    Events.change_changed(preview.project_id, preview.change_id)
  end

  defp run_reported(%ClusterReport.Run{id: id} = report) do
    case {Repo.get(Run, id), report} do
      {%Run{state: state} = run, %{sandbox: :ended}} when state in [:starting, :running] ->
        lost(run, "The sandbox was evicted or stopped.")

      {%Run{state: state} = run, %{runner: :ended}} when state in [:starting, :running] ->
        lost(run, "The runner was evicted or stopped.")

      {%Run{state: :running} = run, %{runner: :missing}} ->
        lost(run, "The runner was evicted or stopped.")

      {%Run{state: :starting, token_issued_at: nil}, %{sandbox: sandbox}}
      when sandbox in [:ready, :none] ->
        case Runs.issue_first_token(id) do
          {:ok, token} -> [token]
          :error -> []
        end

      {%Run{state: :starting, token_issued_at: %DateTime{} = issued_at} = run,
       %{runner: :missing}} ->
        if DateTime.diff(DateTime.utc_now(), issued_at) > @token_grace_seconds,
          do: lost(run, "The runner's token was lost."),
          else: []

      {%Run{state: :starting} = run, _} ->
        Runs.wait(run, report.waiting_for || run.waiting_for)
        []

      _ ->
        []
    end
  end

  defp lost(run, reason) do
    Runs.finish(run, :interrupted, reason)
    []
  end
end
