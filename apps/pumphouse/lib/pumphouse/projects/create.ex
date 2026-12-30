defmodule Pumphouse.Projects.Create do
  @moduledoc """
  Creates a project's repo in a fixed order. The starter files wait for the cluster controller,
  because pushing them starts CI, which must be able to publish. The rulesets go last, because
  they would block the push.
  """
  use Pumphouse.Job
  import Ecto.Query
  alias Pumphouse.Changes.Plan
  alias Pumphouse.{Config, Events, GitHub, Projects, Releases, Repo}
  alias Pumphouse.Projects.{Project, Starter}

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"project_id" => id}}) do
    case Repo.get(Project, id) do
      %Project{state: :creating} = project -> step(project)
      _deleted_or_done -> :ok
    end
  end

  defp step(%Project{github_repo_id: nil} = project) do
    with {:ok, repo_id} <-
           GitHub.create_repo(
             project.name,
             "Built with Pumphouse (#{String.slice(project.nonce, 0, 12)})"
           ) do
      project |> save(github_repo_id: repo_id) |> step()
    end
    |> report(project)
  end

  defp step(%Project{cluster_ready: false}), do: {:snooze, 3}

  defp step(%Project{workflow_version: nil} = project) do
    config = Config.get()
    version = config.accepted_workflow
    repo = Projects.repo(project)
    files = Starter.files(project.name, config.organization, version)

    with :ok <- GitHub.secure_repo(repo),
         {:ok, commit} <- GitHub.push_first_commit(repo, files) do
      project |> first_release(commit, version, files) |> step()
    end
    |> report(project)
  end

  defp step(%Project{} = project) do
    with :ok <- GitHub.protect_main(Projects.repo(project)) do
      save(project, state: :active, error: nil)
      :ok
    end
    |> report(project)
  end

  # The starter project goes straight to staging and production.
  defp first_release(project, commit, version, %{"pumphouse.yaml" => {_mode, contract}}) do
    {:ok, project} =
      Repo.transact(fn ->
        project = save(project, workflow_version: version)

        if project.state == :creating,
          do: Releases.create(project, commit, Plan.health_path(contract), nil)

        {:ok, project}
      end)

    Events.project_changed(project.id)
    project
  end

  defp report({:error, reason}, project) do
    Projects.set_error(project, to_string(reason))
    {:error, reason}
  end

  defp report(result, _project), do: result

  # A deletion that starts in the middle must win, so only a project that is still being created is updated.
  defp save(%Project{id: id}, fields) do
    Repo.update_all(
      from(p in Project,
        where: p.id == ^id and (p.state == :creating or is_nil(p.github_repo_id))
      ),
      set: fields
    )

    Events.project_changed(id)
    Repo.get!(Project, id)
  end
end
