defmodule Pumphouse.Changes do
  @moduledoc "Changes, their gates, and what happens when their branches move."
  import Ecto.Query
  import Pumphouse.Accounts.Actor, only: [is_developer: 1]
  alias Pumphouse.Accounts.{Actor, Person}

  alias Pumphouse.Changes.{
    Approval,
    Branch,
    Change,
    ChangeFile,
    Comment,
    Gate,
    Gates,
    OpenPull,
    Sync
  }

  alias Pumphouse.{Events, GitHub, History, Previews, Projects, Repo, Runs}
  alias Pumphouse.Projects.Project
  alias Pumphouse.Runs.Run

  @stages [:intent, :spec, :build]
  @max_text 20_000

  def list(%Project{id: id}) do
    Repo.all(
      from c in Change,
        where: c.project_id == ^id,
        order_by: [desc: c.number],
        preload: [:gates, :preview]
    )
  end

  def get(%Project{id: id} = project, label) when is_binary(label) do
    with {number, ""} <- Integer.parse(label),
         %Change{} = change <- Repo.get_by(Change, project_id: id, number: number),
         ^label <- Change.label(change) do
      %{
        Repo.preload(change, [:gates, :preview, files: from(f in ChangeFile, order_by: f.path)])
        | project: project
      }
    else
      _ -> nil
    end
  end

  def approvals(%Change{id: id}),
    do: Repo.all(from a in Approval, where: a.change_id == ^id, order_by: a.id, preload: :person)

  def create(%Actor{role: role, person: person}, %Project{state: :active} = project, request)
      when is_developer(role) and is_binary(request) do
    with {:ok, request} <- text(request, "Describe what you want to change.") do
      {:ok, change} =
        Repo.transact(fn ->
          # The number comes from an update, so two people can never get the same one.
          {1, [next]} =
            Repo.update_all(from(p in Project, where: p.id == ^project.id, select: p.next_change),
              inc: [next_change: 1]
            )

          change =
            Repo.insert!(%Change{
              project_id: project.id,
              number: next - 1,
              title: title(request),
              state: :open
            })

          for {name, state} <- Map.from_struct(Gates.new()),
              do: Repo.insert!(%Gate{change_id: change.id, name: name, state: state})

          History.add(project.id, "Created the change",
            change_id: change.id,
            person_id: person.id,
            detail: request
          )

          Runs.add_instruction(change, person, request)
          Runs.start(change, person)
          {:ok, change}
        end)

      Events.change_changed(project.id, change.id)
      {:ok, change}
    end
  end

  def create(%Actor{role: role}, %Project{}, _request) when is_developer(role),
    do: {:error, "The project is not ready yet."}

  def create(%Actor{}, %Project{}, _request), do: {:error, :forbidden}

  defp title(request) do
    line = request |> String.split("\n") |> hd() |> String.trim()
    if String.length(line) > 80, do: String.slice(line, 0, 79) <> "…", else: line
  end

  def text(value, message) when is_binary(value) do
    trimmed = String.trim(value)

    cond do
      trimmed == "" ->
        {:error, message}

      not String.valid?(trimmed) or String.contains?(trimmed, <<0>>) ->
        {:error, "The text is not valid."}

      byte_size(trimmed) > @max_text ->
        {:error, "The text is too long."}

      true ->
        {:ok, trimmed}
    end
  end

  def comments(%Change{id: id}),
    do: Repo.all(from c in Comment, where: c.change_id == ^id, order_by: c.id, preload: :person)

  @doc "Leaves a comment for other people."
  def comment(%Actor{role: role, person: person}, %Change{} = change, comment)
      when is_developer(role) and is_binary(comment) do
    with {:ok, comment} <- text(comment, "Write a comment first.") do
      {:ok, _} =
        Repo.transact(fn ->
          History.add(change.project_id, "Commented",
            change_id: change.id,
            person_id: person.id,
            detail: comment
          )

          {:ok, Repo.insert!(%Comment{change_id: change.id, person_id: person.id, text: comment})}
        end)

      Events.change_changed(change.project_id, change.id)
      :ok
    end
  end

  def comment(%Actor{}, %Change{}, _comment), do: {:error, :forbidden}

  @doc "Sends an instruction to the agent. If no run is active, this starts one."
  def instruct(%Actor{role: role, person: person}, %Change{state: :open} = change, instruction)
      when is_developer(role) and is_binary(instruction) do
    with {:ok, instruction} <- text(instruction, "Write an instruction first.") do
      {:ok, _} =
        Repo.transact(fn ->
          History.add(change.project_id, "Sent an instruction",
            change_id: change.id,
            person_id: person.id,
            detail: instruction
          )

          Runs.add_instruction(change, person, instruction)
          {:ok, Runs.start(change, person)}
        end)

      Events.change_changed(change.project_id, change.id)
      :ok
    end
  end

  def instruct(%Actor{role: role}, %Change{}, _instruction) when is_developer(role),
    do: {:error, "The change is closed."}

  def instruct(%Actor{}, %Change{}, _instruction), do: {:error, :forbidden}

  @doc "Starts another run where the last one stopped, from the last pushed commit."
  def continue(%Actor{role: role, person: person}, %Change{state: :open} = change)
      when is_developer(role) do
    result =
      Repo.transact(fn ->
        last = Runs.latest(change)

        cond do
          Runs.active(change) != nil ->
            {:error, "A run is already active."}

          # Someone else may have continued it since this person's page was drawn.
          last == nil or not Run.continuable?(last) ->
            {:error, "There is no run to continue."}

          true ->
            {:started, run} = Runs.start(change, person)

            History.add(change.project_id, "Continued the run",
              change_id: change.id,
              person_id: person.id
            )

            {:ok, run}
        end
      end)

    Events.change_changed(change.project_id, change.id)
    with {:ok, _run} <- result, do: :ok
  end

  def continue(%Actor{role: role}, %Change{}) when is_developer(role),
    do: {:error, "The change is closed."}

  def continue(%Actor{}, %Change{}), do: {:error, :forbidden}

  @doc "Approves a gate for the commit that the person's page showed."
  def approve(%Actor{role: role, person: person}, %Change{} = change, gate, commit)
      when is_developer(role) and gate in @stages and is_binary(commit) do
    with {:ok, behind?} <- Branch.behind?(change) do
      decide(change, commit, &approved(&1, person, gate, commit, behind?))
    end
  end

  def approve(%Actor{}, %Change{}, _gate, _commit), do: {:error, :forbidden}

  # The approval counts only if the rebase leaves the plan as the approver saw it.
  defp approved(change, person, :build, commit, true) do
    with {:ok, _gates} <- Gates.next(gates(change), {:approved, :build}) do
      change |> set_rebase(:needed) |> Runs.start(person, approved_commit: commit)
      {:ok, :rebasing}
    end
  end

  defp approved(change, person, gate, commit, behind?) do
    with {:ok, _gates} <- gate_event(change, {:approved, gate}) do
      record(change, person, gate, :approved, commit, nil)
      change = if behind?, do: set_rebase(change, :needed), else: change
      Runs.start(change, person)
      {:ok, :approved}
    end
  end

  defp set_rebase(%Change{id: id} = change, rebase) when rebase in [nil, :needed, :conflicts] do
    Repo.update_all(from(c in Change, where: c.id == ^id), set: [rebase: rebase])
    %{change | rebase: rebase}
  end

  @doc "Queues a rebase onto the latest `main`, unless something else has happened to the change."
  def rebase(%Change{head_commit: commit} = change, person) when is_binary(commit) do
    {:ok, _} =
      Repo.transact(fn ->
        change = Repo.get!(Change, change.id)

        if change.state == :open and change.head_commit == commit and Runs.active(change) == nil,
          do: change |> set_rebase(:needed) |> Runs.start(person)

        {:ok, change}
      end)

    Events.change_changed(change.project_id, change.id)
    :ok
  end

  # Runs calls this in the transaction that ends a rebase or a conflict fix.
  @doc "Goes on with whatever the rebase was for."
  def rebased(%Change{} = change, %Run{} = run, conflicts?) when is_boolean(conflicts?) do
    person = run.person_id && Repo.get!(Person, run.person_id)

    if conflicts? do
      # Instructions that were sent earlier are not about the conflicts, so they wait.
      change |> set_rebase(:conflicts) |> Runs.start(person, hold: true)
    else
      change = set_rebase(change, nil)
      stage = next_stage(change)

      cond do
        count_approval(change, run) ->
          Runs.start(change, person)

        stage != :code and Map.fetch!(gates(change), stage) == :closed ->
          Runs.start(change, person)

        true ->
          advance(change)
      end
    end
  end

  defp count_approval(change, %Run{approver_id: id, approved_commit: commit})
       when is_integer(id) do
    with {:ok, _gates} <- gate_event(change, {:approved, :build}) do
      record(change, Repo.get!(Person, id), :build, :approved, commit, nil)
      true
    else
      {:error, :not_waiting} -> false
    end
  end

  defp count_approval(_change, %Run{approver_id: nil}), do: false

  @doc """
  Does what comes next for a change that no run is working on. It can be called at any time,
  and does nothing if the change waits for a person.
  """
  def advance(%Change{} = change) do
    cond do
      author = Runs.held_by(change) ->
        Runs.start(change, author)

      next_stage(change) == :code and change.head_commit != nil ->
        Oban.insert!(OpenPull.new(%{change_id: change.id}))

      true ->
        :ok
    end

    :ok
  end

  @doc "Rejects a gate. The comment becomes the agent's next instruction."
  def reject(%Actor{role: role, person: person}, %Change{} = change, gate, commit, comment)
      when is_developer(role) and gate in @stages and is_binary(commit) and is_binary(comment) do
    with {:ok, comment} <- text(comment, "Say what should change.") do
      decide(change, commit, fn change ->
        with {:ok, _gates} <- gate_event(change, {:rejected, gate}) do
          record(change, person, gate, :rejected, commit, comment)
          Runs.add_instruction(change, person, comment)
          Runs.start(change, person)
          {:ok, :rejected}
        end
      end)
    end
  end

  def reject(%Actor{}, %Change{}, _gate, _commit, _comment), do: {:error, :forbidden}

  # The commit must still be the branch's latest one on GitHub, and nobody else may have acted first.
  defp decide(%Change{} = change, commit, decision) do
    project = Repo.get!(Project, change.project_id)

    with {:ok, latest} <- GitHub.branch_head(Projects.repo(project), Change.branch(change)),
         :ok <- same_commit(change, latest, commit) do
      result =
        Repo.transact(fn ->
          change = Repo.get!(Change, change.id)

          cond do
            change.state != :open ->
              {:error, "The change is closed."}

            change.head_commit != commit ->
              {:error, "The branch has moved. Look at the new version first."}

            Runs.active(change) != nil ->
              {:error, "Wait until the agent has finished."}

            true ->
              decision.(change)
          end
        end)

      Events.change_changed(change.project_id, change.id)

      case result do
        {:error, :not_waiting} ->
          {:error, "Someone else has already acted on this gate, or it is not ready."}

        other ->
          other
      end
    end
  end

  defp same_commit(_change, commit, commit), do: :ok

  defp same_commit(change, _latest, _commit) do
    enqueue_sync(change)
    {:error, "The branch has moved. Look at the new version first."}
  end

  defp record(change, person, gate, decision, commit, comment) do
    Repo.insert!(%Approval{
      change_id: change.id,
      person_id: person.id,
      gate: gate,
      decision: decision,
      commit: commit,
      comment: comment
    })

    action = if decision == :approved, do: "Approved the #{gate}", else: "Rejected the #{gate}"

    History.add(change.project_id, action,
      change_id: change.id,
      person_id: person.id,
      commit: commit,
      detail: comment
    )
  end

  def gates(%Change{id: id}) do
    struct!(Gates, Repo.all(from g in Gate, where: g.change_id == ^id, select: {g.name, g.state}))
  end

  @doc "Sends an event through the gate function and stores the result."
  def gate_event(%Change{id: id} = change, event) do
    before = gates(change)

    with {:ok, after_event} <- Gates.next(before, event) do
      for name <- Gates.names(), Map.fetch!(before, name) != Map.fetch!(after_event, name) do
        Repo.update_all(from(g in Gate, where: g.change_id == ^id and g.name == ^name),
          set: [state: Map.fetch!(after_event, name)]
        )
      end

      {:ok, after_event}
    end
  end

  @doc """
  Asks people to decide on the current stage if its file exists. This happens when a run ends, or
  when a file arrives after its run ended.
  """
  def offer(%Change{} = change) do
    stage = next_stage(change)

    if stage != :code and Change.stage_text(change, stage) do
      {:ok, _gates} = gate_event(change, {:ready, stage})
    end

    :ok
  end

  @doc "The stage that the next run works on. Code comes after the Build gate."
  def next_stage(%Change{} = change) do
    case Gates.current(gates(change)) do
      stage when stage in @stages -> stage
      _later -> :code
    end
  end

  def enqueue_sync(%Change{id: id}), do: Oban.insert!(Sync.new(%{change_id: id}))

  @doc "Checks every open change against GitHub, because GitHub does not resend events that the app missed."
  def sync_all do
    for id <- Repo.all(from c in Change, where: c.state == :open, select: c.id),
        do: Oban.insert!(Sync.new(%{change_id: id}))

    :ok
  end

  @doc "Records the state of a change's pull request."
  def pull_changed(%Change{} = change, number, state)
      when is_integer(number) and state in [:open, :closed] do
    before = Repo.get!(Change, change.id)

    if {before.pull_number, before.pull_state} != {number, state} do
      Repo.transact(fn ->
        Repo.update_all(from(c in Change, where: c.id == ^change.id),
          set: [pull_number: number, pull_state: state]
        )

        action =
          if state == :open, do: "Opened the pull request", else: "The pull request was closed"

        History.add(change.project_id, action, change_id: change.id, commit: before.head_commit)
        {:ok, Previews.refresh(Repo.get!(Change, change.id))}
      end)

      Events.change_changed(change.project_id, change.id)
    end

    :ok
  end
end
