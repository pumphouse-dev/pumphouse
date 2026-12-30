defmodule Pumphouse.RunsTest do
  use Pumphouse.Case
  alias Pumphouse.{Changes, Projects, Runs}
  alias Pumphouse.Changes.Branch
  alias Pumphouse.Runs.{Run, RunToken}

  defp update(fields),
    do:
      struct!(Protocol.RunUpdate, Keyword.merge([state: :running, events: [], costs: []], fields))

  test "a run token works only for its own run, until it expires or the run ends" do
    project = project()
    one = change(project, "One")
    two = change(project, "Two")
    {run, token} = start_run(one)
    {_other, other_token} = start_run(two)

    path = &"/api/projects/shop/changes/#{&1}/runs/#{&2}"

    ask = fn token, path ->
      dispatch(json(token), PumphouseWeb.InternalEndpoint, :get, path).status
    end

    assert ask.(token, path.("0001", run.id)) == 200
    assert ask.(other_token, path.("0001", run.id)) == 401
    assert ask.(token, path.("0002", run.id)) == 401
    assert ask.(token, path.("0001", run.id + 1)) == 401
    assert ask.("nonsense", path.("0001", run.id)) == 401

    renewed =
      dispatch(
        json(token),
        PumphouseWeb.InternalEndpoint,
        :post,
        path.("0001", run.id) <> "/tokens"
      )

    assert %{"token" => new_token} = json_response(renewed, 201)
    assert ask.(new_token, path.("0001", run.id)) == 200

    Repo.update_all(from(t in RunToken, where: t.run_id == ^run.id),
      set: [expires_at: DateTime.add(DateTime.utc_now(), -1)]
    )

    assert ask.(token, path.("0001", run.id)) == 401

    assert dispatch(
             json(token),
             PumphouseWeb.InternalEndpoint,
             :post,
             path.("0001", run.id) <> "/tokens"
           ).status == 401

    Runs.finish(Runs.active(two), :stopped, nil)
    assert Runs.authenticate(other_token) == :error
  end

  test "a run's first token is given out once, and the database holds only its hash" do
    change = change(project())
    Runs.start_queued()
    run = Runs.active(change)
    ready = [%{id: run.id, sandbox: "ready", runner: "missing"}]
    assert %{tokens: [%{token: token}]} = report(runs: ready)
    assert %{tokens: []} = report(runs: ready)
    assert Repo.one(RunToken).token_hash == :crypto.hash(:sha256, token)
  end

  test "a run whose token is lost or never used becomes interrupted" do
    change = change(project())
    Runs.start_queued()
    run = Runs.active(change)
    report(runs: [%{id: run.id, sandbox: "ready", runner: "missing"}])
    old = DateTime.add(DateTime.utc_now(), -2, :minute)
    Repo.update_all(Run, set: [token_issued_at: old])
    report(runs: [%{id: run.id, sandbox: "ready", runner: "missing"}])
    assert Repo.get(Run, run.id).state == :interrupted

    :ok = Changes.continue(actor(), change)
    {run, token} = start_run(change)
    Repo.update_all(Run, set: [token_issued_at: DateTime.add(DateTime.utc_now(), -20, :minute)])
    booted_at = DateTime.add(DateTime.utc_now(), -1, :hour)
    Runs.interrupt_silent(DateTime.utc_now())
    assert Repo.get(Run, run.id).state == :starting
    Runs.interrupt_silent(booted_at)
    assert Repo.get(Run, run.id).state == :interrupted
    assert Runs.authenticate(token) == :error
  end

  test "an evicted run is interrupted, does not restart, and continues from the last pushed commit" do
    change = change_at(project(), :code)
    {run, _token} = start_run(change)
    commit = Fake.push(Projects.get("shop").github_repo_id, "changes/0001", %{"app.py" => "half"})

    :ok =
      Runs.update(
        run,
        update(
          pushed: commit,
          events: [%Protocol.RunEvent{sequence: 1, kind: :message, text: "Halfway there"}]
        )
      )

    report(runs: [%{id: run.id, sandbox: "ready", runner: "ended"}])
    assert Repo.get(Run, run.id).state == :interrupted
    Runs.start_queued()
    assert Runs.active(change) == nil

    :ok = Changes.continue(actor(), reload(change))
    {next, _token} = start_run(change)
    assert {:ok, %{stage: :code, base: ^commit, history: history}} = Runs.describe(next, true)
    assert history =~ "Halfway there"
  end

  # Moves the clock forward for a run, as if everything that happened to it was that long ago.
  defp later(run, minutes) do
    fields = Map.take(Repo.get!(Run, run.id), [:last_seen_at, :token_issued_at])

    past =
      for {field, %DateTime{} = at} <- fields, do: {field, DateTime.add(at, -minutes, :minute)}

    Repo.update_all(from(r in Run, where: r.id == ^run.id), set: past)
  end

  defp minutes_ago(minutes), do: DateTime.add(DateTime.utc_now(), -minutes, :minute)

  test "after a long outage of the app, the run is interrupted and waits for a person" do
    project = project()
    change = change_at(project, :code)
    {run, token} = start_run(change)
    commit = Fake.push(project.github_repo_id, "changes/0001", %{"app.py" => "half"})
    :ok = Runs.update(run, update(pushed: commit))

    # The app was down for ten minutes and has just started. A runner that is still trying gets its turn.
    later(run, 10)
    Runs.interrupt_silent(minutes_ago(0))
    assert Runs.active(change)
    assert Pumphouse.Inbox.list() == []

    # Nothing was heard from it for as long as a runner keeps trying.
    Runs.interrupt_silent(minutes_ago(7))
    assert Runs.active(change) == nil
    assert %{state: :interrupted, error: "The runner stopped responding."} = Runs.latest(change)
    assert Runs.authenticate(token) == :error
    assert [%{run: %{state: :interrupted}}] = Pumphouse.Inbox.list()
    assert Pumphouse.Cluster.desired().runs == []

    # Nothing restarts by itself, however long it takes.
    for _ <- 1..3, do: Runs.start_queued()
    run_jobs()
    assert Runs.active(change) == nil

    :ok = Changes.continue(actor(:developer), reload(change))
    {next, _token} = start_run(change)
    assert {:ok, %{stage: :code, base: ^commit}} = Runs.describe(next, true)
    assert Pumphouse.Inbox.list() == []
  end

  test "a runner that is heard from is not interrupted" do
    change = change(project())
    {run, _token} = start_run(change)
    {:ok, _} = Runs.describe(run, true)
    later(run, 5)
    Runs.interrupt_silent(minutes_ago(60))
    assert Runs.active(change)
    later(run, 5)
    :ok = Runs.update(run, update([]))
    Runs.interrupt_silent(minutes_ago(60))
    assert Runs.active(change)
  end

  test "an evicted run continues without a rebase, even when main has moved" do
    project = project()
    first = change(project, "One")
    {run, _token} = start_run(first)
    {:ok, %{base: start}} = Runs.describe(run, true)

    # Nothing was pushed yet, so the next run starts from the same commit of main.
    Fake.push(project.github_repo_id, "main", %{"README.md" => "new"})
    report(runs: [%{id: run.id, sandbox: "ended", runner: "running"}])
    assert %{state: :interrupted} = Runs.latest(first)
    :ok = Changes.continue(actor(), first)
    {run, _token} = start_run(first)
    assert {:ok, %{base: ^start}} = Runs.describe(run, true)

    commit =
      Fake.push(project.github_repo_id, "changes/0001", %{"changes/0001/intent.md" => "# I"})

    :ok = Runs.update(run, update(pushed: commit))
    Fake.push(project.github_repo_id, "main", %{"README.md" => "newer"})
    report(runs: [%{id: run.id, sandbox: "ready", runner: "ended"}])
    :ok = Changes.continue(actor(), reload(first))
    {run, _token} = start_run(first)
    assert {:ok, %{base: ^commit}} = Runs.describe(run, true)
    assert reload(first).head_commit == commit
  end

  test "a run that ends to wait for a person leaves nothing running" do
    change = change(project())
    Runs.start_queued()
    assert [%{change: "0001"}] = Pumphouse.Cluster.desired().runs
    change = agent_finishes(change, %{"changes/0001/intent.md" => "# Intent"})
    assert Pumphouse.Cluster.desired().runs == []
    {:ok, :rejected} = Changes.reject(actor(), change, :intent, change.head_commit, "Shorter")
    Runs.start_queued()
    assert [%{change: "0001"}] = Pumphouse.Cluster.desired().runs
  end

  test "a push is found even when GitHub answers with the old commit for a moment" do
    change = change(project())
    {run, _token} = start_run(change)
    repo = Projects.get("shop").github_repo_id
    commit = Fake.push(repo, "changes/0001", %{"changes/0001/intent.md" => "# Intent"})
    {:ok, _} = Runs.describe(run, false)
    Fake.answer_late(nil, 2)
    :ok = Runs.update(run, update(pushed: commit))
    :ok = Runs.update(run, update(state: :finished))
    assert Changes.gates(change).intent == :waiting
  end

  test "a stage file that arrives after its run ended can still be decided on" do
    change = change(project())
    {run, _token} = start_run(change)
    Runs.finish(run, :interrupted, nil)
    assert Changes.gates(change).intent == :closed
    repo = Projects.get("shop").github_repo_id
    commit = Fake.push(repo, "changes/0001", %{"changes/0001/intent.md" => "# Intent"})
    {:ok, _} = Branch.moved(change, commit)
    assert Changes.gates(change).intent == :waiting
  end

  test "costs count once, and the spending limit stops the next call and the next run" do
    project = project()
    change = change(project)
    {run, _token} = start_run(change)
    assert {:ok, %{budget_left: true}} = Runs.describe(run, false)

    cost = %Protocol.Cost{
      sequence: 1,
      input_tokens: 1_000_000,
      cached_tokens: 400_000,
      output_tokens: 100_000
    }

    :ok = Runs.update(run, update(costs: [cost]))
    :ok = Runs.update(run, update(costs: [cost]))

    # 600,000 fresh tokens at $1.50, 400,000 cached at $0.15, and 100,000 output at $7.50 per million.
    assert Projects.spent_this_month(project) == 900_000 + 60_000 + 750_000

    :ok = Runs.update(run, update(costs: [%{cost | sequence: 2, output_tokens: 3_000_000}]))
    assert {:ok, %{budget_left: false}} = Runs.describe(run, false)
    :ok = Runs.update(run, update(state: :over_budget))
    assert Repo.get(Run, run.id).state == :over_budget

    :ok = Changes.continue(actor(), change)
    Runs.start_queued()
    assert Runs.active(change) == nil
    assert Runs.latest(change).state == :over_budget
  end

  test "a project runs at most three agents at once" do
    project = project()
    changes = for n <- 1..4, do: change(project, "Change #{n}")
    Runs.start_queued()
    assert Enum.map(changes, &Runs.active(&1).state) == [:starting, :starting, :starting, :queued]
    Runs.finish(Runs.active(hd(changes)), :stopped, nil)
    Runs.start_queued()
    assert Runs.active(List.last(changes)).state == :starting
  end

  test "instructions reach an active run in order, and a late one starts the next run" do
    change = change(project())
    {run, _token} = start_run(change)
    assert {:ok, %{instructions: [%{text: "Add a page"}]}} = Runs.describe(run, false)
    :ok = Changes.instruct(actor(), change, "First")
    :ok = Changes.instruct(actor(:developer), change, "Second")
    {:ok, described} = Runs.describe(run, false)

    assert Enum.map(described.instructions, &{&1.author, &1.text}) == [
             {"owner", "Add a page"},
             {"owner", "First"},
             {"dev", "Second"}
           ]

    assert Runs.active(change).id == run.id

    :ok = Changes.instruct(actor(), change, "Too late")
    Runs.finish(run, :finished, nil)
    next = Runs.active(change)
    assert next.id != run.id
    assert [%{text: "Too late"}] = Runs.instructions(next)
  end

  test "only one run can be active, even if the code tries to start two" do
    change = change(project())
    run = Runs.active(change)
    assert {:active, _} = Runs.start(change, person())

    assert_raise Ecto.ConstraintError, fn ->
      Repo.insert!(%Run{
        change_id: change.id,
        project_id: run.project_id,
        stage: :intent,
        state: :queued
      })
    end
  end
end
