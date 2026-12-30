defmodule Pumphouse.Webhooks do
  @moduledoc """
  Handles GitHub's events. An event only says which change to look at, and the change's state is then
  read from GitHub. Events that carry what people wrote, such as issues and comments, are dropped.
  """
  import Ecto.Query
  alias Pumphouse.{Changes, Config, Releases, Repo, Secret}
  alias Pumphouse.Changes.Change
  alias Pumphouse.Projects.Project

  def signed?(body, "sha256=" <> signature) when is_binary(body) do
    Secret.equal?(
      signature,
      Base.encode16(:crypto.mac(:hmac, :sha256, Config.get().webhook_secret, body), case: :lower)
    )
  end

  def signed?(_body, _signature), do: false

  def handle("push", %{"ref" => "refs/heads/" <> branch, "repository" => %{"id" => repo_id}}),
    do: branch_changed(repo_id, branch)

  def handle("pull_request", %{
        "action" => action,
        "pull_request" => %{"head" => %{"ref" => branch, "repo" => %{"id" => repo_id}}}
      })
      when action in ["opened", "reopened", "closed"],
      do: branch_changed(repo_id, branch)

  def handle("workflow_run", %{
        "workflow_run" => %{"head_branch" => "main"},
        "repository" => %{"id" => repo_id}
      })
      when is_integer(repo_id) do
    with %Project{} = project <- Repo.get_by(Project, github_repo_id: repo_id),
         %{} <- Releases.unbuilt(project) do
      Releases.enqueue_sync(project.id)
      :ok
    else
      nil -> :ignored
    end
  end

  def handle("workflow_run", %{
        "workflow_run" => %{"head_branch" => branch},
        "repository" => %{"id" => repo_id}
      }),
      do: branch_changed(repo_id, branch)

  def handle(_event, _payload), do: :ignored

  defp branch_changed(repo_id, "changes/" <> label) when is_integer(repo_id) do
    with {number, ""} <- Integer.parse(label),
         %Change{} = change <-
           Repo.one(
             from c in Change,
               join: p in assoc(c, :project),
               where: p.github_repo_id == ^repo_id and c.number == ^number and c.state == :open
           ) do
      Changes.enqueue_sync(change)
      :ok
    else
      _ -> :ignored
    end
  end

  defp branch_changed(_repo_id, _branch), do: :ignored
end
