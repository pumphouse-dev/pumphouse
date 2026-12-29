defmodule Pumphouse.Changes.OpenPull do
  @moduledoc "Opens a change's pull request once its checks have passed in the sandbox."
  use Pumphouse.Job
  alias Pumphouse.Changes.Change
  alias Pumphouse.{Changes, Config, GitHub, Projects, Repo}
  alias Pumphouse.Projects.Project

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"change_id" => id}}) do
    with %Change{state: :open} = change <- Repo.get(Change, id),
         %Project{state: :active} = project <- Repo.get(Project, change.project_id) do
      url =
        "#{Config.app_url(Config.get())}/projects/#{project.name}/changes/#{Change.label(change)}"

      title = "#{Change.label(change)}: #{change.title}"

      with {:ok, number} <-
             GitHub.open_pull(
               Projects.repo(project),
               Change.branch(change),
               title,
               "This change is managed in Pumphouse: #{url}"
             ) do
        Changes.pull_changed(change, number, :open)
        Changes.enqueue_sync(change)
        :ok
      end
    else
      _ -> :ok
    end
  end
end
