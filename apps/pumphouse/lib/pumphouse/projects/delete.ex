defmodule Pumphouse.Projects.Delete do
  @moduledoc "Deletes a project's cluster resources, then its repo, and then its records. Each attempt continues where the last one stopped."
  use Pumphouse.Job
  import Ecto.Query
  alias Pumphouse.{Events, GitHub, Projects, Repo}
  alias Pumphouse.Projects.{Create, Project}

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"project_id" => id}}) do
    case Repo.get(Project, id) do
      %Project{state: :deleting} = project -> step(project)
      _gone -> :ok
    end
  end

  defp step(%Project{github_repo_id: nil} = project) do
    # A creation that is in progress may be about to record a repo.
    if creating?(project), do: {:snooze, 3}, else: remove(project)
  end

  defp step(%Project{cluster_removed: false}), do: {:snooze, 3}

  defp step(%Project{github_repo_id: repo_id} = project) do
    case GitHub.delete_repo(repo_id) do
      :ok ->
        remove(project)

      {:error, reason} ->
        Projects.set_error(project, to_string(reason))
        {:error, reason}
    end
  end

  defp remove(%Project{id: id}) do
    Repo.delete_all(from p in Project, where: p.id == ^id)
    Events.project_changed(id)
    :ok
  end

  defp creating?(%Project{id: id}) do
    Repo.exists?(
      from j in Oban.Job,
        where:
          j.worker == ^inspect(Create) and j.state == "executing" and j.args["project_id"] == ^id
    )
  end
end
