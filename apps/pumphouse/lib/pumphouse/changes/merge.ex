defmodule Pumphouse.Changes.Merge do
  @moduledoc """
  Merges a project's approved changes, one at a time and in the order in which they were approved.

  A change that is behind `main` is rebased instead, and comes back here once its checks have
  passed again. GitHub's own rules refuse any merge that this module should not have asked for.
  """
  use Pumphouse.Job
  import Ecto.Query
  alias Pumphouse.Changes.{Approval, Branch, Change, Checks, Failure, Gate, Gates}
  alias Pumphouse.{Changes, Events, GitHub, History, Previews, Projects, Releases, Repo, Runs}
  alias Pumphouse.Projects.Project
  alias Pumphouse.Runs.Run

  # GitHub can need a moment before it counts a check that was just reported.
  @tries 4
  @wait 500
  @retry_seconds 60

  @doc "Looks for a change to merge, if the project has an approved one."
  def wake(project_id) when is_integer(project_id) do
    if approved(project_id) != [], do: Oban.insert!(new(%{project_id: project_id}))
    :ok
  end

  @doc "Continues the merges that were cut off when the app stopped."
  def resume_all do
    for id <- Repo.all(from c in Change, where: c.state == :merging, select: c.project_id),
        do: Oban.insert!(new(%{project_id: id}))

    :ok
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"project_id" => id}}) do
    case Repo.get(Project, id) do
      %Project{state: :active} = project ->
        case Repo.get_by(Change, project_id: id, state: :merging) do
          nil -> id |> approved() |> choose(project)
          change -> merge(change, Projects.repo(project), @tries)
        end

      _ ->
        :ok
    end
  end

  # A change that GitHub refused goes last, so it does not hold up the others.
  defp approved(project_id) do
    open =
      from g in Gate,
        join: c in assoc(g, :change),
        where: c.project_id == ^project_id and c.state == :open and g.state == :approved,
        group_by: g.change_id,
        having: count(g.id) == ^length(Gates.names()),
        select: g.change_id

    Repo.all(
      from c in Change,
        join: a in Approval,
        on: a.change_id == c.id and a.gate == :pull_request and a.decision == :approved,
        where: c.id in subquery(open),
        group_by: c.id,
        order_by: [not is_nil(c.merge_error), max(a.id)]
    )
  end

  defp choose([], _project), do: :ok

  defp choose([change | others], project) do
    case progress(change) do
      :stuck -> choose(others, project)
      :busy -> :ok
      :ready -> go_on(change, project)
    end
  end

  defp go_on(change, project) do
    with {:ok, false} <- Branch.behind?(change),
         {:ok, change} <- claim(change) do
      merge(change, Projects.repo(project), @tries)
    else
      {:ok, true} -> Changes.rebase(change, nil)
      {:error, :not_ready} -> {:snooze, 1}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Whether an approved change can merge now, will be able to without anyone's help, or needs a
  person first.
  """
  def progress(%Change{state: :open, pull_state: :open} = change) do
    run = Runs.active(change)

    cond do
      Gates.current(Changes.gates(change)) != nil -> :stuck
      match?(%Run{stage: :code}, run) or Runs.held_by(change) != nil -> :stuck
      run != nil -> :busy
      not Changes.settled?(change) or Failure.of(change) != nil -> :stuck
      change.rebase != nil or Checks.missing(change) != [] -> :busy
      true -> :ready
    end
  end

  def progress(%Change{}), do: :stuck

  # From here on, nobody can start a run, decide on a gate, or close the change.
  defp claim(%Change{id: id, head_commit: commit}) do
    result =
      Repo.transact(fn ->
        change = Repo.get!(Change, id)

        if change.head_commit == commit and progress(change) == :ready do
          save(change, state: :merging)
          {:ok, %{change | state: :merging}}
        else
          {:error, :not_ready}
        end
      end)

    with {:ok, change} <- result, do: changed(change)
    result
  end

  defp merge(%Change{pull_number: number, head_commit: commit} = change, repo, tries) do
    # An earlier attempt may have merged it without recording that.
    with {:ok, nil} <- GitHub.merge_commit(repo, number),
         :ok <- if(tries == @tries, do: GitHub.report_ready(repo, commit, true), else: :ok),
         {:ok, merged} <- GitHub.merge_pull(repo, number, commit) do
      merged(change, merged)
    else
      {:ok, merged} when is_binary(merged) ->
        merged(change, merged)

      {:refused, _reason} when tries > 1 ->
        Process.sleep(@wait)
        merge(change, repo, tries - 1)

      {:refused, reason} ->
        refused(change, repo, reason)

      {:error, reason} ->
        Repo.update_all(merging(change), set: [merge_error: to_string(reason)])
        changed(change)
        {:error, reason}
    end
  end

  defp merged(%Change{} = change, commit) do
    {:ok, _} =
      Repo.transact(fn ->
        unless Repo.get!(Change, change.id).state == :merged do
          save(change,
            state: :merged,
            merged_commit: commit,
            merge_error: nil,
            pull_state: :closed
          )

          History.add(change.project_id, "Merged the change",
            change_id: change.id,
            commit: commit,
            detail: "The approved commit was #{change.head_commit}."
          )

          Previews.refresh(Repo.get!(Change, change.id))
          project = Repo.get!(Project, change.project_id)
          Releases.create(project, commit, change.health_path || "/", change)
          wake(change.project_id)
        end

        {:ok, nil}
      end)

    changed(change)
  end

  # The commit must not stay ready to merge while people may be asking for more work.
  defp refused(change, repo, reason) do
    with :ok <- GitHub.report_ready(repo, change.head_commit, false) do
      {:ok, _} =
        Repo.transact(fn ->
          Repo.update_all(merging(change), set: [state: :open, merge_error: reason])

          if change.merge_error != reason,
            do:
              History.add(change.project_id, "GitHub refused the merge",
                change_id: change.id,
                commit: change.head_commit,
                detail: reason
              )

          # This comes before the sync, which would otherwise ask for another attempt at once.
          Oban.insert!(new(%{project_id: change.project_id}, schedule_in: @retry_seconds))
          Changes.enqueue_sync(change)
          {:ok, nil}
        end)

      changed(change)
    end
  end

  # Another job may have finished the merge in the meantime.
  defp merging(%Change{id: id}), do: from(c in Change, where: c.id == ^id and c.state == :merging)

  defp save(%Change{id: id}, fields),
    do: Repo.update_all(from(c in Change, where: c.id == ^id), set: fields)

  defp changed(change), do: Events.change_changed(change.project_id, change.id)
end
