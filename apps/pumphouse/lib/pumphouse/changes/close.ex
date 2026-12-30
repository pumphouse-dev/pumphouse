defmodule Pumphouse.Changes.Close do
  @moduledoc """
  Closes a change's pull request and removes its preview and image. Its branch and its records stay.
  Each attempt continues where the last one stopped.
  """
  use Pumphouse.Job
  import Ecto.Query
  alias Pumphouse.Changes.Change
  alias Pumphouse.{Events, GitHub, Previews, Projects, Repo}
  alias Pumphouse.Projects.Project

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"change_id" => id}}) do
    # Deleting a project removes all of this as well.
    with %Change{state: :closing} = change <- Repo.get(Change, id),
         %Project{state: :active} = project <- Repo.get(Project, change.project_id) do
      close(change, Projects.repo(project))
    else
      _ -> :ok
    end
  end

  defp close(change, repo) do
    with :ok <- close_pull(change, repo),
         :removed <- Previews.withdraw(change) do
      save(change, state: :closed, close_error: nil)
    else
      :removing ->
        {:snooze, 3}

      {:error, reason} ->
        save(change, close_error: to_string(reason))
        {:error, reason}
    end
  end

  # The pull request is looked up, because it may have opened a moment before the change was closed.
  defp close_pull(change, repo) do
    with {:ok, %{number: number, state: state}} <-
           GitHub.find_pull(repo, Change.branch(change)),
         :ok <- if(state == :open, do: GitHub.close_pull(repo, number), else: :ok) do
      if change.pull_state != :closed, do: save(change, pull_number: number, pull_state: :closed)
      :ok
    else
      {:ok, nil} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp save(%Change{id: id} = change, fields) do
    Repo.update_all(from(c in Change, where: c.id == ^id), set: fields)
    Events.change_changed(change.project_id, id)
  end
end
