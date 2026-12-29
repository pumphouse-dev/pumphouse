defmodule Pumphouse.Projects.UpgradeWorkflow do
  @moduledoc "Moves one project's `main` to the accepted version of the shared CI workflow."
  use Pumphouse.Job
  import Ecto.Query
  alias Pumphouse.{Config, Events, GitHub, History, Projects, Repo}
  alias Pumphouse.Projects.{Project, Starter}

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"project_id" => id}}) do
    config = Config.get()
    version = config.accepted_workflow

    case Repo.get(Project, id) do
      %Project{state: :active, workflow_version: current} = project when current != version ->
        upgrade(project, version, Starter.workflow(config.organization, version))

      _done ->
        :ok
    end
  end

  defp upgrade(project, version, text) do
    repo = Projects.repo(project)

    # An earlier attempt may have moved main without recording it.
    with {:ok, current} <- GitHub.read_file(repo, Starter.workflow_path(), "main"),
         :ok <-
           if(current == text,
             do: :ok,
             else: GitHub.upgrade_workflow(repo, Starter.workflow_path(), text)
           ) do
      Repo.update_all(from(p in Project, where: p.id == ^project.id),
        set: [workflow_version: version, error: nil]
      )

      History.add(project.id, "Upgraded the shared CI workflow", detail: version)
      Events.project_changed(project.id)
      :ok
    else
      {:error, reason} ->
        Projects.set_error(project, "The workflow upgrade will be retried. #{reason}")
        {:error, reason}
    end
  end
end
