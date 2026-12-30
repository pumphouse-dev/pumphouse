defmodule Pumphouse.Releases.Sync do
  @moduledoc """
  Reads from GitHub how the CI of a project's building release is doing. A run that ended
  without reporting a result makes the release fail.
  """
  use Pumphouse.Job
  alias Pumphouse.{CI, GitHub, Projects, Releases, Repo}
  alias Pumphouse.Projects.Project

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"project_id" => id}}) do
    with %Project{state: state} = project when state != :deleting <- Repo.get(Project, id),
         %{commit: commit} <- Releases.unbuilt(project),
         {:ok, %{} = run} <- GitHub.ci_run(Projects.repo(project), commit) do
      CI.seen(project, nil, commit, run)
    else
      {:error, reason} -> {:error, reason}
      _ -> :ok
    end
  end
end
