defmodule Pumphouse.Previews do
  @moduledoc "Decides which image each change's preview should run."
  import Ecto.Query
  alias Pumphouse.Changes.Change
  alias Pumphouse.CI.Result
  alias Pumphouse.Releases.Environment
  alias Pumphouse.Repo

  @doc "Brings a change's preview in line with its pull request and the CI result of its latest commit."
  def refresh(%Change{} = change) do
    preview = Repo.get_by(Environment, change_id: change.id)

    case {change, preview, passed(change)} do
      {%Change{state: :open, pull_state: :open}, preview, %Result{digest: digest}} ->
        deploy(change, preview, digest)

      {%Change{state: :open, pull_state: :open}, _preview, nil} ->
        :ok

      {%Change{}, %Environment{state: state} = preview, _}
      when state not in [:removing, :removed] ->
        remove(preview)

      {%Change{}, _preview, _} ->
        :ok
    end
  end

  defp deploy(change, preview, digest) do
    health_path = change.health_path || "/"

    case preview do
      nil ->
        Repo.insert!(%Environment{
          project_id: change.project_id,
          change_id: change.id,
          kind: :preview,
          state: :pending,
          digest: digest,
          health_path: health_path,
          woken_at: DateTime.utc_now()
        })

      %Environment{digest: ^digest, health_path: ^health_path, state: state}
      when state in [:pending, :healthy, :failed] ->
        :ok

      %Environment{} ->
        save(preview,
          state: :pending,
          digest: digest,
          health_path: health_path,
          error: nil,
          asleep: false,
          woken_at: DateTime.utc_now()
        )
    end

    :ok
  end

  @doc "An image that is published after its pull request or its change closed also has to be deleted."
  def published_late(%Change{state: state, pull_state: pull_state} = change)
      when pull_state == :closed or state in [:closing, :closed] do
    case Repo.get_by(Environment, change_id: change.id) do
      nil -> remove_images(change)
      %Environment{} = preview -> remove(preview)
    end
  end

  def published_late(%Change{}), do: :ok

  @doc "Has the controller remove whatever a change has in the cluster and the registry, and says how far it is."
  def withdraw(%Change{} = change) do
    case Repo.get_by(Environment, change_id: change.id) do
      %Environment{state: state} when state in [:removing, :removed] ->
        state

      nil ->
        remove_images(change)
        :removing

      %Environment{} = preview ->
        remove(preview)
        :removing
    end
  end

  # CI also publishes images for a change that never had a preview.
  defp remove_images(change) do
    Repo.insert!(%Environment{
      project_id: change.project_id,
      change_id: change.id,
      kind: :preview,
      state: :removing
    })

    :ok
  end

  defp remove(preview), do: save(preview, state: :removing, error: nil, asleep: false)

  defp save(%Environment{id: id}, fields) do
    Repo.update_all(from(e in Environment, where: e.id == ^id), set: fields)
    :ok
  end

  defp passed(%Change{project_id: project_id, head_commit: commit}) when is_binary(commit) do
    Repo.get_by(Result, project_id: project_id, commit: commit, state: :passed)
  end

  defp passed(%Change{}), do: nil
end
