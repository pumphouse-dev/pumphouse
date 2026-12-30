defmodule Pumphouse.Installation do
  @moduledoc "What the owner's commands can learn about the app."
  import Ecto.Query
  alias Pumphouse.Changes.Change
  alias Pumphouse.Projects.Project
  alias Pumphouse.Releases.Environment
  alias Pumphouse.Repo
  alias Pumphouse.Runs.Run

  def describe do
    unhealthy =
      from(e in Environment,
        where: e.state in [:pending, :failed] and not is_nil(e.digest) and not e.asleep,
        preload: :change
      )
      |> Repo.all()
      |> Enum.group_by(& &1.project_id)

    projects =
      for project <- Repo.all(from p in Project, order_by: p.name) do
        sites = Map.get(unhealthy, project.id, [])

        %Protocol.Installation.Project{
          name: project.name,
          state: project.state,
          unhealthy_previews: for(%{kind: :preview} = e <- sites, do: Change.label(e.change)),
          unhealthy_sites: for(%{kind: kind} when kind != :preview <- sites, do: kind),
          error: project.error
        }
      end

    active = Repo.aggregate(from(r in Run, where: r.state in [:starting, :running]), :count)
    %Protocol.Installation{healthy: true, active_runs: active, projects: projects}
  end
end
