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
    Checks,
    Comment,
    Failure,
    Gate,
    Gates
  }

  alias Pumphouse.Changes.{Close, Merge, OpenPull, Sync}
  alias Pumphouse.{Events, GitHub, History, Previews, Projects, Repo, Reviews, Runs}
  alias Pumphouse.Projects.Project
  alias Pumphouse.Runs.Run

  @stages [:intent, :spec, :build]
  @gates Gates.names()
  @max_text 20_000
  # At this length, any title fits in Protocol.Run and in the title of a pull request on GitHub.
  @max_title 120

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

  # This counts code points, because one visible character can have any number of bytes.
  defp title(request) do
    line = request |> String.split("\n") |> hd() |> String.trim()

    case line |> String.codepoints() |> Enum.split(@max_title) do
      {_all, []} -> line
      {start, _rest} -> Enum.join(Enum.drop(start, -1)) <> "…"
    end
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
  def instruct(%Actor{role: role, person: person}, %Change{} = change, instruction)
      when is_developer(role) and is_binary(instruction) do
    with {:ok, instruction} <- text(instruction, "Write an instruction first.") do
      while_open(change, fn change ->
        History.add(change.project_id, "Sent an instruction",
          change_id: change.id,
          person_id: person.id,
          detail: instruction
        )

        Runs.add_instruction(change, person, instruction)
        Runs.start(change, person)
        :ok
      end)
    end
  end

  def instruct(%Actor{}, %Change{}, _instruction), do: {:error, :forbidden}

  # Someone may have merged or closed the change since the person's page was drawn.
  defp while_open(%Change{} = change, action) do
    result =
      Repo.transact(fn ->
        change = Repo.get!(Change, change.id)

        case Change.refusal(change) || action.(change) do
          :ok -> {:ok, nil}
          {:ok, value} -> {:ok, value}
          {:error, reason} -> {:error, reason}
          refusal when is_binary(refusal) -> {:error, refusal}
        end
      end)

    Events.change_changed(change.project_id, change.id)

    case result do
      {:ok, nil} -> :ok
      other -> other
    end
  end

  @doc "Sends the failure of a commit to the agent, as an instruction from the person who decided to."
  def send_failure(%Actor{role: role, person: person}, %Change{} = change, commit)
      when is_developer(role) and is_binary(commit) do
    while_open(change, fn change ->
      case Failure.of(change) do
        %Failure{commit: ^commit} = failure ->
          History.add(change.project_id, "Sent the failure to the agent",
            change_id: change.id,
            person_id: person.id,
            commit: commit
          )

          Runs.add_instruction(change, person, Failure.instruction(failure))
          Runs.start(change, person)
          :ok

        _ ->
          {:error, "This failure is out of date, or the agent already has it."}
      end
    end)
  end

  def send_failure(%Actor{}, %Change{}, _commit), do: {:error, :forbidden}

  @doc "Closes a change for good. The person confirms it by naming the change."
  def close(%Actor{role: role, person: person}, %Change{} = change, confirmation)
      when is_developer(role) and is_binary(confirmation) do
    if confirmation == Change.label(change) do
      while_open(change, fn change ->
        # With this set, the end of the run leads to nothing else.
        Repo.update_all(from(c in Change, where: c.id == ^change.id), set: [state: :closing])
        Runs.end_all(from(r in Run, where: r.change_id == ^change.id), :stopped, nil)

        History.add(change.project_id, "Closed the change",
          change_id: change.id,
          person_id: person.id,
          commit: change.head_commit
        )

        Oban.insert!(Close.new(%{change_id: change.id}))
        # The change may have held up the merge of another one.
        Merge.wake(change.project_id)
      end)
    else
      {:error, "Confirm that you want to close this change."}
    end
  end

  def close(%Actor{}, %Change{}, _confirmation), do: {:error, :forbidden}

  @doc "Starts another run where the last one stopped, from the last pushed commit."
  def continue(%Actor{role: role, person: person}, %Change{} = change)
      when is_developer(role) do
    while_open(change, fn change ->
      last = Runs.latest(change)

      cond do
        Runs.active(change) != nil ->
          {:error, "A run is already active."}

        # Someone else may have continued it since this person's page was drawn.
        last == nil or not Run.continuable?(last) ->
          {:error, "There is no run to continue."}

        true ->
          # A review starts over, unless someone has asked for work that would make it useless.
          review? = last.stage == :review and Runs.held_by(change) == nil
          {:started, _run} = Runs.start(change, person, review: review?)

          History.add(change.project_id, "Continued the run",
            change_id: change.id,
            person_id: person.id
          )

          :ok
      end
    end)
  end

  def continue(%Actor{}, %Change{}), do: {:error, :forbidden}

  @doc "Approves a gate for the commit that the person's page showed."
  def approve(%Actor{role: role, person: person}, %Change{} = change, gate, commit)
      when is_developer(role) and gate in @gates and is_binary(commit) do
    with {:ok, behind?} <- Branch.behind?(change) do
      decide(change, commit, &approved(&1, person, gate, commit, behind?))
    end
  end

  def approve(%Actor{}, %Change{}, _gate, _commit), do: {:error, :forbidden}

  # The checks have to finish again after a rebase, so the approval cannot wait for them.
  defp approved(change, person, gate, commit, behind?) when gate in [:test, :pull_request] do
    with {:ok, _gates} <- Gates.next(gates(change), {:approved, gate}),
         [] <- Checks.missing(change) do
      if behind? do
        change |> set_rebase(:needed) |> Runs.start(person)
        {:ok, :rechecking}
      else
        {:ok, _gates} = gate_event(change, {:approved, gate})
        record(change, person, gate, :approved, commit, nil)
        advance(change)
        {:ok, :approved}
      end
    else
      {:error, reason} -> {:error, reason}
      _missing -> {:error, "The checks of the latest commit are not finished."}
    end
  end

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

  @doc """
  Goes on with a change after one of its runs has ended. Runs calls this in the same transaction.
  A run that did not finish leads to nothing by itself.
  """
  def run_ended(%Change{} = change, %Run{stage: stage, state: :finished} = run, result)
      when stage in [:rebase, :conflicts] do
    if result[:conflicts] do
      # Instructions that were sent earlier are not about the conflicts, so they wait.
      change |> set_rebase(:conflicts) |> Runs.start(person(run), hold: true)
    else
      change |> set_rebase(nil) |> rebased(run)
    end

    :ok
  end

  def run_ended(%Change{} = change, %Run{stage: :review, state: :finished} = run, result) do
    findings = result[:findings]
    :ok = Reviews.complete(run, findings)

    if Enum.any?(findings, &(&1.severity == :major)),
      do: {:ok, _gates} = gate_event(change, :major_finding)

    advance(change)
  end

  def run_ended(%Change{} = change, %Run{stage: :code, state: :finished}, _result) do
    if next_stage(change) == :code and Runs.held_by(change) == nil,
      do: open_pull(change),
      else: advance(change)
  end

  def run_ended(%Change{} = change, %Run{}, _result), do: advance(change)

  defp person(%Run{person_id: nil}), do: nil
  defp person(%Run{person_id: id}), do: Repo.get!(Person, id)

  # Goes on with whatever the rebase was for.
  defp rebased(change, run) do
    stage = next_stage(change)

    cond do
      count_approval(change, run) ->
        Runs.start(change, person(run))

      stage != :code and Map.fetch!(gates(change), stage) == :closed ->
        Runs.start(change, person(run))

      stage == :code and Runs.held_by(change) == nil ->
        open_pull(change)

      true ->
        advance(change)
    end
  end

  defp open_pull(%Change{head_commit: commit} = change) when is_binary(commit) do
    Oban.insert!(OpenPull.new(%{change_id: change.id}))
    :ok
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
  def advance(%Change{id: id}) do
    change = Repo.get!(Change, id)

    if change.state == :open and Runs.active(change) == nil do
      offer(change)
      if change.rebase == nil and settled?(change), do: next_step(change)
    end

    # Whatever has happened to this change can let another one go first.
    Merge.wake(change.project_id)
  end

  @doc "Whether the change's last run finished, or no longer matters."
  def settled?(%Change{} = change), do: settled?(change, Runs.latest(change))

  # Nothing starts by itself after a run that did not finish, except the review of a newer commit.
  defp settled?(_change, nil), do: true
  defp settled?(_change, %Run{state: :finished}), do: true

  defp settled?(change, %Run{stage: :review} = run),
    do: Reviews.of_run(run).commit != change.head_commit

  defp settled?(_change, %Run{}), do: false

  defp next_step(change) do
    cond do
      author = Runs.held_by(change) ->
        Runs.start(change, author)

      next_stage(change) != :code or change.pull_state == :closed or change.head_commit == nil ->
        :ok

      change.pull_state == nil ->
        open_pull(change)

      Reviews.pending_fix(change) ->
        Runs.start(change, nil)

      Reviews.current(change) == nil ->
        Runs.start(change, nil, review: true)

      true ->
        :ok
    end
  end

  @doc "Rejects a gate. The comment becomes the agent's next instruction."
  def reject(%Actor{role: role, person: person}, %Change{} = change, gate, commit, comment)
      when is_developer(role) and gate in @gates and is_binary(commit) and is_binary(comment) do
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
         :ok <- same_commit(change, latest, commit),
         {:error, :not_waiting} <-
           while_open(change, fn change ->
             cond do
               change.head_commit != commit ->
                 {:error, "The branch has moved. Look at the new version first."}

               Runs.active(change) != nil ->
                 {:error, "Wait until the agent has finished."}

               true ->
                 decision.(change)
             end
           end) do
      {:error, "Someone else has already acted on this gate, or it is not ready."}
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

    name = gate |> Atom.to_string() |> String.replace("_", " ")
    action = if decision == :approved, do: "Approved the #{name}", else: "Rejected the #{name}"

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

  # Asks people to decide on the current gate if its work is done, and no longer if it is not.
  defp offer(change) do
    gate = Gates.current(gates(change))

    event =
      cond do
        gate == nil -> nil
        gate in @stages -> if Change.stage_text(change, gate), do: {:ready, gate}
        Checks.missing(change) == [] -> {:ready, gate}
        true -> {:started, gate}
      end

    if event, do: {:ok, _gates} = gate_event(change, event)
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

    Merge.resume_all()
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
        change = Repo.get!(Change, change.id)
        Previews.refresh(change)
        {:ok, advance(change)}
      end)

      Events.change_changed(change.project_id, change.id)
    end

    :ok
  end
end
