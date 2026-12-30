defmodule Pumphouse.Changes.OpenPull do
  @moduledoc """
  Opens a change's pull request once its checks have passed in the sandbox. This starts the Test
  stage, so a branch that is behind `main` is rebased first.
  """
  use Pumphouse.Job
  alias Pumphouse.Changes.{Branch, Change}
  alias Pumphouse.{Changes, Config, GitHub, Projects, Repo, Runs}
  alias Pumphouse.Projects.Project

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"change_id" => id}}) do
    with %Change{state: :open} = change <- Repo.get(Change, id),
         %Project{state: :active} = project <- Repo.get(Project, change.project_id),
         # A run that has started since then leads back here when it ends.
         {nil, :code} <- {Runs.active(change), Changes.next_stage(change)},
         {:ok, behind?} <- Branch.behind?(change) do
      if behind?,
        do: Changes.rebase(change, Runs.latest(change).person),
        else: open(change, project)
    else
      {:error, reason} -> {:error, reason}
      _ -> :ok
    end
  end

  defp open(change, project) do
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
      # The change may have closed while GitHub was answering.
      if Repo.get!(Change, change.id).state == :open do
        Changes.pull_changed(change, number, :open)
        Changes.advance(change)
        Changes.enqueue_sync(change)
        :ok
      else
        GitHub.close_pull(Projects.repo(project), number)
      end
    end
  end
end
