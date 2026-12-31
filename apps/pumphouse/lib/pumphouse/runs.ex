defmodule Pumphouse.Runs do
  @moduledoc "Agent runs: starting, instructing, and ending them, and what their runners may read and report."
  import Ecto.Query
  import Pumphouse.Accounts.Actor, only: [is_developer: 1]
  alias Pumphouse.Accounts.{Actor, Person}
  alias Pumphouse.Changes.{Branch, Change}
  alias Pumphouse.{Changes, Config, Events, History, Projects, Repo, Reviews, Secret}
  alias Pumphouse.Projects.{Limits, Project}
  alias Pumphouse.Reviews.Finding
  alias Pumphouse.Runs.{Instruction, ModelCost, Record, Run, RunEvent, RunToken}

  @token_minutes 60
  # A runner keeps trying for five minutes when it cannot reach the app.
  @silence_minutes 6
  @token_wait_minutes 15
  @push_tries 12
  @push_wait 250

  def active(%Change{id: id}) do
    Repo.one(from r in Run, where: r.change_id == ^id and r.state in ^Run.active_states())
  end

  def latest(%Change{id: id}) do
    Repo.one(
      from r in Run, where: r.change_id == ^id, order_by: [desc: r.id], limit: 1, preload: :person
    )
  end

  @doc "The latest run of each of the changes, by the change's ID."
  def latest_of(changes) when is_list(changes) do
    ids = for %Change{id: id} <- changes, do: id
    latest = from r in Run, where: r.change_id in ^ids, group_by: r.change_id, select: max(r.id)
    Map.new(Repo.all(from r in Run, where: r.id in subquery(latest)), &{&1.change_id, &1})
  end

  def list(%Change{id: id}),
    do:
      Repo.all(from r in Run, where: r.change_id == ^id, order_by: [desc: r.id], preload: :person)

  def get(%Change{id: change_id}, id) when is_integer(id) do
    Repo.one(from r in Run, where: r.id == ^id and r.change_id == ^change_id, preload: :person)
  end

  def events(%Run{id: id}),
    do: Repo.all(from e in RunEvent, where: e.run_id == ^id, order_by: e.sequence)

  def instructions(%Run{id: id}),
    do: Repo.all(from i in Instruction, where: i.run_id == ^id, order_by: i.id, preload: :person)

  @doc "What the person who created a change asked for, which is its first instruction."
  def request(%Change{id: id}) do
    Repo.one!(
      from i in Instruction,
        where: i.change_id == ^id,
        order_by: i.id,
        limit: 1,
        select: i.text
    )
  end

  def cost(%Run{id: id}),
    do:
      Repo.one(
        from c in ModelCost, where: c.run_id == ^id, select: coalesce(sum(c.microdollars), 0)
      )

  @doc """
  Adds an instruction. An active run gets it directly, if it has an agent that works on the
  change. Otherwise, the instruction is held for the next run that does.
  """
  def add_instruction(%Change{} = change, %Person{id: person_id}, text) when is_binary(text) do
    run =
      case active(change) do
        %Run{stage: stage} when stage in [:rebase, :review] -> nil
        run -> run
      end

    Repo.insert!(%Instruction{
      change_id: change.id,
      person_id: person_id,
      text: text,
      run_id: run && run.id
    })
  end

  defp held(change_id),
    do: from(i in Instruction, where: i.change_id == ^change_id and is_nil(i.run_id))

  @doc "The instructions that wait for the next run that works on the change, oldest first."
  def waiting_instructions(%Change{id: id}),
    do: Repo.all(from i in held(id), order_by: i.id, preload: :person)

  @doc "The person who sent the latest instruction that no run has yet."
  def held_by(%Change{id: id}) do
    Repo.one(
      from i in held(id),
        join: p in assoc(i, :person),
        order_by: [desc: i.id],
        limit: 1,
        select: p
    )
  end

  @doc """
  Queues the run that the change needs next, unless one is already active. Without a person,
  the run counts as started by Pumphouse. Options:

  - `review` starts a review where code would come next.
  - `hold` leaves held instructions for a later run.
  - `approved_commit` makes the person's Build approval depend on the rebase.
  """
  def start(%Change{state: :open} = change, person, options \\ []) do
    person_id = person && person.id

    case active(change) do
      nil ->
        stage = next_kind(change, options[:review] == true)
        fixes = if stage == :code, do: Reviews.pending_fix(change)
        approved_commit = options[:approved_commit]

        run =
          Repo.insert!(%Run{
            change_id: change.id,
            project_id: change.project_id,
            person_id: person_id,
            stage: stage,
            state: :queued,
            approver_id: approved_commit && person_id,
            approved_commit: approved_commit,
            fixes_review_id: fixes && fixes.id
          })

        if stage == :review, do: Reviews.begin(run, change.head_commit)

        unless stage in [:rebase, :review] or options[:hold],
          do: Repo.update_all(held(change.id), set: [run_id: run.id])

        for gate <- gates_of(stage),
            do: {:ok, _gates} = Changes.gate_event(change, {:started, gate})

        {:started, run}

      %Run{} = run ->
        {:active, run}
    end
  end

  # No other work starts until the branch is where it has to be.
  defp next_kind(%Change{rebase: :needed}, _review?), do: :rebase
  defp next_kind(%Change{rebase: :conflicts}, _review?), do: :conflicts

  defp next_kind(%Change{rebase: nil} = change, review?) do
    case Changes.next_stage(change) do
      :code -> if review?, do: :review, else: :code
      stage -> stage
    end
  end

  # These gates cannot be decided while the run changes what they are about.
  defp gates_of(stage) when stage in [:intent, :spec, :build], do: [stage]

  defp gates_of(stage) when stage in [:code, :rebase, :conflicts, :review],
    do: [:test, :pull_request]

  @doc "Forgets the approval that a rebase would have counted, because the plan has to be looked at again."
  def drop_approval(%Change{id: id}) do
    Repo.update_all(
      from(r in Run, where: r.change_id == ^id and r.state in ^Run.active_states()),
      set: [approver_id: nil, approved_commit: nil]
    )

    :ok
  end

  def stop(%Actor{role: role, person: person}, %Run{id: id} = run) when is_developer(role) do
    # Only the first of two people stops the run, so the history names one of them.
    if end_all(from(r in Run, where: r.id == ^id), :stopped, nil) == 1,
      do:
        History.add(run.project_id, "Stopped the run",
          change_id: run.change_id,
          person_id: person.id
        )

    :ok
  end

  def stop(%Actor{}, %Run{}), do: {:error, :forbidden}

  @doc "Ends a run that is still active. Its tokens stop working at once."
  def finish(%Run{id: id}, state, error, options \\ [])
      when state in [:finished, :stopped, :interrupted, :over_budget, :failed] do
    end_all(from(r in Run, where: r.id == ^id), state, error, options)
    :ok
  end

  def end_all(query, state, error, options \\ []) do
    active = from r in query, where: r.state in ^Run.active_states()

    {:ok, ended} =
      Repo.transact(fn ->
        runs = Repo.all(active)
        for run <- runs, do: end_run(run, state, error, options)
        {:ok, runs}
      end)

    for run <- ended do
      Events.change_changed(run.project_id, run.change_id)
      Events.run_events(run.id, [])
    end

    length(ended)
  end

  defp end_run(run, state, error, options) do
    Repo.update_all(from(r in Run, where: r.id == ^run.id),
      set: [state: state, error: error, ended_at: DateTime.utc_now(), waiting_for: nil]
    )

    Repo.delete_all(from t in RunToken, where: t.run_id == ^run.id)

    # An instruction that arrived too late for this run goes to the next one.
    Repo.update_all(
      from(i in Instruction, where: i.run_id == ^run.id and is_nil(i.delivered_at)),
      set: [run_id: nil]
    )

    Changes.run_ended(Repo.get!(Change, run.change_id), Repo.get!(Run, run.id), options)
  end

  # The scheduler calls these.

  @doc "Starts queued runs that fit within their project's limits."
  def start_queued do
    queued = Repo.all(from r in Run, where: r.state == :queued, order_by: r.id, preload: :project)

    for run <- queued do
      busy =
        Repo.aggregate(
          from(r in Run,
            where: r.project_id == ^run.project_id and r.state in [:starting, :running],
            where: r.stage not in ^Run.unlimited()
          ),
          :count
        )

      %Limits{active_runs: limit} = Projects.limits(run.project)

      cond do
        run.project.state != :active ->
          :ok

        Run.sandbox?(run) and not Projects.budget_left?(run.project) ->
          finish(run, :over_budget, over_budget())

        run.stage not in Run.unlimited() and busy >= limit ->
          wait(
            run,
            "The project already has #{limit} active #{if limit == 1, do: "run", else: "runs"}."
          )

        true ->
          begin(run)
      end
    end

    :ok
  end

  def over_budget, do: "The project reached its monthly spending limit."

  defp begin(run) do
    Repo.update_all(from(r in Run, where: r.id == ^run.id and r.state == :queued),
      set: [
        state: :starting,
        started_at: DateTime.utc_now(),
        waiting_for: "The cluster is starting the run. A new node takes about two minutes."
      ]
    )

    Events.change_changed(run.project_id, run.change_id)
    Events.run_events(run.id, [])
  end

  def wait(%Run{waiting_for: same}, same), do: :ok

  def wait(%Run{} = run, reason) when is_binary(reason) or is_nil(reason) do
    Repo.update_all(from(r in Run, where: r.id == ^run.id), set: [waiting_for: reason])
    Events.run_events(run.id, [])
  end

  @doc "Ends runs whose runner never used its token or has gone silent. Time before the app started does not count."
  def interrupt_silent(booted_at) do
    now = DateTime.utc_now()
    silent = Enum.max([DateTime.add(now, -@silence_minutes, :minute)], DateTime)
    unused = DateTime.add(now, -@token_wait_minutes, :minute)

    if DateTime.before?(booted_at, silent) do
      end_all(
        from(r in Run, where: r.state == :running and r.last_seen_at < ^silent),
        :interrupted,
        "The runner stopped responding."
      )
    end

    if DateTime.before?(booted_at, unused) do
      end_all(
        from(r in Run, where: r.state == :starting and r.token_issued_at < ^unused),
        :interrupted,
        "The runner never started."
      )
    end

    :ok
  end

  # The cluster controller calls this.

  @doc "Creates a run's first token. This works once, so a token that is lost cannot be asked for again."
  def issue_first_token(id) when is_integer(id) do
    query =
      from r in Run, where: r.id == ^id and r.state == :starting and is_nil(r.token_issued_at)

    case Repo.update_all(query, set: [token_issued_at: DateTime.utc_now()]) do
      {1, _} -> {:ok, new_token(id)}
      {0, _} -> :error
    end
  end

  defp new_token(run_id) do
    token = Secret.generate()
    expires_at = DateTime.add(DateTime.utc_now(), @token_minutes, :minute)

    Repo.insert!(%RunToken{
      run_id: run_id,
      token_hash: Secret.hash(token),
      expires_at: expires_at
    })

    %Protocol.RunToken{run: run_id, token: token, expires_at: DateTime.to_iso8601(expires_at)}
  end

  # The runner calls these.

  @doc "Finds the active run that a token belongs to."
  def authenticate(token) when is_binary(token) do
    query =
      from t in RunToken,
        join: r in assoc(t, :run),
        where: t.token_hash == ^Secret.hash(token) and t.expires_at > ^DateTime.utc_now(),
        where: r.state in [:starting, :running],
        select: r,
        preload: []

    case Repo.one(query) do
      nil -> :error
      %Run{} = run -> {:ok, Repo.preload(run, [:project, :change])}
    end
  end

  def renew_token(%Run{id: id}), do: new_token(id)

  @doc "What a runner reads before every model call. Reading marks the run's instructions as delivered."
  def describe(%Run{} = run, include_history?) when is_boolean(include_history?) do
    run = touch(run)
    project = Repo.get!(Project, run.project_id)
    # A reviewing agent gets no more than the commit to look at.
    review? = run.stage == :review
    instructions = instructions(run)
    ids = for %Instruction{delivered_at: nil, id: id} <- instructions, do: id

    if ids != [] do
      Repo.update_all(from(i in Instruction, where: i.id in ^ids),
        set: [delivered_at: DateTime.utc_now()]
      )

      Events.run_events(run.id, [])
    end

    with {:ok, base} <- base(project, run) do
      {:ok,
       %Protocol.Run{
         id: run.id,
         project: project.name,
         change: Change.label(run.change),
         stage: run.stage,
         active: Run.active?(run),
         budget_left: Projects.budget_left?(project),
         repository: Projects.full_name(project),
         branch: Change.branch(run.change),
         base: base,
         model: Config.get().model,
         title: if(review?, do: "", else: run.change.title),
         instructions:
           Enum.map(
             instructions,
             &%Protocol.Instruction{id: &1.id, author: &1.person.username, text: &1.text}
           ),
         history: if(include_history? and not review?, do: Record.text(run)),
         findings: Enum.map(Reviews.to_fix(run), &finding/1)
       }}
    end
  end

  defp finding(%Finding{} = finding) do
    fields = Map.take(finding, [:severity, :path, :line, :summary, :detail])
    struct!(Protocol.Finding, fields)
  end

  # A change's branch starts from the latest main when its first run begins.
  defp base(_project, %Run{stage: :review} = run), do: {:ok, Reviews.of_run(run).commit}

  defp base(_project, %Run{change: %Change{head_commit: commit}}) when is_binary(commit),
    do: {:ok, commit}

  defp base(_project, %Run{change: %Change{base_commit: commit}}) when is_binary(commit),
    do: {:ok, commit}

  defp base(project, %Run{change: %Change{id: id}}) do
    case Pumphouse.GitHub.branch_head(Projects.repo(project), "main") do
      {:ok, commit} when is_binary(commit) ->
        Repo.update_all(from(c in Change, where: c.id == ^id), set: [base_commit: commit])
        {:ok, commit}

      {:ok, nil} ->
        {:error, "the project has no main branch"}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp touch(run) do
    Repo.update_all(from(r in Run, where: r.id == ^run.id and r.state in [:starting, :running]),
      set: [state: :running, last_seen_at: DateTime.utc_now(), waiting_for: nil]
    )

    # Pages read the new state as soon as they hear about it, so it has to be stored first.
    if run.state == :starting, do: Events.change_changed(run.project_id, run.change_id)

    Repo.preload(Repo.get!(Run, run.id), :change)
  end

  @doc "Stores what a runner reports. A push is checked against GitHub and not taken on trust."
  def update(%Run{} = run, %Protocol.RunUpdate{} = update) do
    run = touch(run)
    store_events(run, update.events)
    store_costs(run, update.costs)

    with :ok <- if(update.pushed, do: pushed(run, update.pushed, @push_tries), else: :ok) do
      cond do
        run.stage == :review and update.state == :finished and update.findings == nil ->
          finish(run, :failed, "The review ended without a result.")

        update.state != :running ->
          finish(run, update.state, update.error,
            conflicts: update.conflicts,
            findings: update.findings
          )

        # A push can reopen an earlier gate, and then this run has nothing more that it may do.
        run.stage in [:intent, :spec, :build, :code] and
            Changes.next_stage(run.change) != run.stage ->
          finish(run, :finished, nil)

        true ->
          :ok
      end
    end
  end

  # GitHub can answer with the old commit for a moment after a push.
  defp pushed(run, commit, tries) do
    project = Repo.get!(Project, run.project_id)

    case Pumphouse.GitHub.branch_head(Projects.repo(project), Change.branch(run.change)) do
      {:ok, head} when head != commit and tries > 1 ->
        Process.sleep(@push_wait)
        pushed(run, commit, tries - 1)

      # Someone else may have pushed since.
      {:ok, head} when is_binary(head) ->
        with {:ok, _change} <- Branch.moved(run.change, head), do: :ok

      {:ok, nil} ->
        {:error, "the branch does not exist"}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp store_events(_run, []), do: :ok

  defp store_events(run, events) do
    now = DateTime.utc_now()

    rows =
      for e <- events,
          do: %{
            run_id: run.id,
            sequence: e.sequence,
            kind: e.kind,
            text: e.text,
            inserted_at: now
          }

    Repo.insert_all(RunEvent, rows, on_conflict: :nothing)
    Events.run_events(run.id, Enum.map(rows, &struct!(RunEvent, &1)))
  end

  defp store_costs(run, costs) do
    prices = Config.get().prices
    now = DateTime.utc_now()

    rows =
      for c <- costs do
        fresh = max(c.input_tokens - c.cached_tokens, 0)

        total =
          fresh * prices.input + c.cached_tokens * prices.cached + c.output_tokens * prices.output

        %{
          project_id: run.project_id,
          run_id: run.id,
          sequence: c.sequence,
          input_tokens: c.input_tokens,
          cached_tokens: c.cached_tokens,
          output_tokens: c.output_tokens,
          microdollars: div(total + 999_999, 1_000_000),
          inserted_at: now
        }
      end

    if rows != [], do: Repo.insert_all(ModelCost, rows, on_conflict: :nothing)
  end
end
