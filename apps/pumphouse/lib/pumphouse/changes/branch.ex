defmodule Pumphouse.Changes.Branch do
  @moduledoc """
  Records where a change's branch is, and works out what each move means for the gates.

  Everything is read from GitHub, so it makes no difference who pushed or who reported it.
  """
  import Ecto.Query
  alias Pumphouse.{Changes, Events, GitHub, History, Previews, Projects, Repo, Runs}
  alias Pumphouse.Changes.{Change, ChangeFile, Plan}
  alias Pumphouse.Projects.Project
  alias Pumphouse.Runs.Run

  @stages [:intent, :spec, :build]

  @doc "Whether `main` has commits that the branch does not contain."
  def behind?(%Change{head_commit: head} = change) when is_binary(head) do
    with {:ok, %{behind: behind}} <- GitHub.compare(repo(change), "main", head),
         do: {:ok, behind > 0}
  end

  defp repo(change), do: Projects.repo(Repo.get!(Project, change.project_id))

  @doc "Records a move to a commit. A push that anyone made reopens the gates that it affects."
  def moved(%Change{} = change, commit) when is_binary(commit) do
    change = Repo.get!(Change, change.id)

    if change.head_commit == commit or change.state != :open do
      {:ok, change}
    else
      repo = repo(change)

      with {:ok, now} <- GitHub.compare(repo, "main", commit),
           {:ok, rebase} <- rebase(repo, change, now),
           {:ok, intent} <- GitHub.read_file(repo, Change.stage_path(change, :intent), commit),
           {:ok, spec} <- GitHub.read_file(repo, Change.stage_path(change, :spec), commit),
           {:ok, build} <- GitHub.read_file(repo, Change.stage_path(change, :build), commit),
           {:ok, contract} <- GitHub.read_file(repo, "pumphouse.yaml", commit) do
        after_move = %{
          change
          | head_commit: commit,
            title: title(intent) || change.title,
            base_commit: now.merge_base,
            intent_text: intent,
            spec_text: spec,
            build_text: build,
            health_path: Plan.health_path(contract || ""),
            rebase: if(now.behind > 0, do: change.rebase)
        }

        store(change, after_move, events(change, after_move, rebase, now.files), now.files)
      end
    end
  end

  # Until the intent names the change, its title comes from the request.
  defp title(intent) do
    with title when is_binary(title) <- Plan.title(intent || ""), do: Change.fit_title(title)
  end

  # The branch was rebased if it now leaves main at another commit than before.
  defp rebase(_repo, %Change{head_commit: nil}, _now), do: {:ok, nil}
  defp rebase(_repo, %Change{base_commit: base}, %{merge_base: base}), do: {:ok, nil}

  defp rebase(repo, %Change{base_commit: base, head_commit: head}, %{merge_base: new_base}) do
    with {:ok, before} <- GitHub.compare(repo, base, head),
         {:ok, main} <- GitHub.compare(repo, base, new_base),
         do: {:ok, %{before: before.files, main: main.files}}
  end

  # A stage file counts as edited when its text differs, however it got that way.
  defp events(before, now, rebase, files) do
    edited = Enum.filter(@stages, &(Change.stage_text(before, &1) != Change.stage_text(now, &1)))

    case rebase do
      nil ->
        [{:pushed, edited}]

      %{} ->
        {touched?, pushed?} = effect(before, now, rebase, files)
        conflicts? = before.rebase == :conflicts

        [
          if(edited != [] or pushed?, do: {:pushed, edited}),
          cond do
            conflicts? -> {:rebased, :conflicts}
            touched? -> {:rebased, :touched}
            true -> {:rebased, :untouched}
          end
        ]
        |> Enum.reject(&is_nil/1)
    end
  end

  # Says whether main touched the change's files, and whether files that main did not touch were edited.
  defp effect(before, now, %{before: old, main: main}, new) do
    if :too_many in [old, main, new] do
      {true, false}
    else
      main = MapSet.new(main, & &1.path)
      planned = Plan.files(before.build_text || "") ++ Plan.files(now.build_text || "")
      files = planned ++ Enum.map(old ++ new, & &1.path)
      contents = &MapSet.new(for file <- &1, file.path not in main, do: {file.path, file.sha})
      {Enum.any?(files, &(&1 in main)), contents.(old) != contents.(new)}
    end
  end

  defp store(change, now, events, files) do
    # Another report may have recorded a move while GitHub was answering.
    same_head = from c in Change, where: c.id == ^change.id and c.state == :open

    same_head =
      if change.head_commit,
        do: where(same_head, [c], c.head_commit == ^change.head_commit),
        else: where(same_head, [c], is_nil(c.head_commit))

    fields =
      now
      |> Map.take([
        :head_commit,
        :title,
        :base_commit,
        :intent_text,
        :spec_text,
        :build_text,
        :health_path,
        :rebase
      ])
      |> Map.to_list()
      |> Keyword.merge(merge_error: nil, files_incomplete: files == :too_many)

    result =
      Repo.transact(fn ->
        case Repo.update_all(same_head, set: fields) do
          {1, _} ->
            store_files(change, Plan.files(now.build_text || ""), files)
            for event <- events, do: {:ok, _gates} = Changes.gate_event(change, event)
            close_waiting(change, events)
            if events != [{:rebased, :untouched}], do: Runs.drop_approval(change)
            change = Repo.get!(Change, change.id)

            History.add(change.project_id, moved_how(events),
              change_id: change.id,
              commit: change.head_commit
            )

            Previews.refresh(change)
            restart_review(change)
            Changes.advance(change)
            {:ok, change}

          {0, _} ->
            {:error, "the branch moved again"}
        end
      end)

    Events.change_changed(change.project_id, change.id)
    result
  end

  # The result of a review that is still going would not count for the new commit.
  defp restart_review(change) do
    with %Run{stage: :review} = run <- Runs.active(change),
         do:
           Runs.finish(run, :stopped, "The branch moved, so its new commit needs another review.")
  end

  # A gate that waits for a decision on the old commit closes until its work is done again.
  defp close_waiting(change, events) do
    outdated =
      if {:rebased, :touched} in events or {:rebased, :conflicts} in events,
        do: [:build, :test, :pull_request],
        else: [:test, :pull_request]

    for gate <- outdated, do: {:ok, _gates} = Changes.gate_event(change, {:started, gate})
  end

  defp moved_how(events) do
    if Enum.any?(events, &match?({:rebased, _}, &1)),
      do: "The branch was rebased",
      else: "The branch moved"
  end

  defp store_files(change, planned, changed) do
    changed = if changed == :too_many, do: [], else: changed
    patches = Map.new(changed, &{&1.path, &1.patch})
    Repo.delete_all(from f in ChangeFile, where: f.change_id == ^change.id)

    rows =
      for path <- Enum.uniq(planned ++ Map.keys(patches)) do
        %{
          change_id: change.id,
          path: path,
          planned: path in planned,
          changed: is_map_key(patches, path),
          patch: patches[path] && String.slice(patches[path], 0, 200_000)
        }
      end

    for chunk <- Enum.chunk_every(rows, 200), do: Repo.insert_all(ChangeFile, chunk)
  end
end
