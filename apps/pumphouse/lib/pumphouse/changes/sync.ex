defmodule Pumphouse.Changes.Sync do
  @moduledoc """
  Reads a change's branch, pull request, and CI from GitHub and handles any difference.

  Webhooks and the app's own start both end up here, so an event that was missed is
  handled in the same way as one that arrived.
  """
  use Pumphouse.Job
  alias Pumphouse.Changes.{Branch, Change}
  alias Pumphouse.{Changes, CI, GitHub, Projects, Repo}
  alias Pumphouse.Projects.Project

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"change_id" => id}}) do
    with %Change{state: :open} = change <- Repo.get(Change, id),
         %Project{state: :active} = project <- Repo.get(Project, change.project_id) do
      sync(change, project)
    else
      _ -> :ok
    end
  end

  defp sync(change, project) do
    repo = Projects.repo(project)
    branch = Change.branch(change)

    with {:ok, head} when is_binary(head) <- GitHub.branch_head(repo, branch),
         {:ok, change} <- Branch.moved(change, head),
         {:ok, pull} <- GitHub.find_pull(repo, branch),
         :ok <- if(pull, do: Changes.pull_changed(change, pull.number, pull.state), else: :ok),
         {:ok, ci_run} <- GitHub.ci_run(repo, head) do
      if ci_run, do: CI.seen(project, change, head, ci_run)
      Changes.advance(change)
    else
      {:ok, nil} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end
end
