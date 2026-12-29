defmodule Pumphouse.Installation do
  @moduledoc "What the owner's commands can learn about the app."
  import Ecto.Query
  alias Pumphouse.Changes.Change
  alias Pumphouse.Projects.Project
  alias Pumphouse.Releases.Environment
  alias Pumphouse.Repo
  alias Pumphouse.Runs.Run

  def describe do
    previews =
      from e in Environment,
        where: e.kind == :preview and e.state != :healthy and e.state not in [:removing, :removed]

    unhealthy =
      previews
      |> preload(:change)
      |> Repo.all()
      |> Enum.group_by(& &1.project_id, &Change.label(&1.change))

    projects =
      for project <- Repo.all(from p in Project, order_by: p.name) do
        %Protocol.Installation.Project{
          name: project.name,
          state: project.state,
          unhealthy_previews: Map.get(unhealthy, project.id, []),
          error: project.error
        }
      end

    active = Repo.aggregate(from(r in Run, where: r.state in [:starting, :running]), :count)
    %Protocol.Installation{healthy: true, active_runs: active, projects: projects}
  end
end
