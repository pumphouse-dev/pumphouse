defmodule Pumphouse.RebasingTest do
  use Pumphouse.Case
  alias Pumphouse.{Changes, Cluster, Inbox, Projects, Runs}
  alias Pumphouse.Changes.Branch

  @plan "# Build\n\n## Files\n\n- `app.py`\n- `later.py`\n"
  @names Pumphouse.Changes.Gates.names()

  defp approve(change, gate), do: Changes.approve(actor(), change, gate, change.head_commit)
  defp states(change), do: change |> Changes.gates() |> Map.take(@names)
  defp approved(change), do: for({name, :approved} <- states(change), do: name) |> Enum.sort()
  defp repo, do: Projects.get("shop").github_repo_id

  defp describe(run) do
    {:ok, described} = Runs.describe(run, true)
    described
  end

  # The build plan waits for a decision, and the branch may already have code.
  defp planned(files \\ %{}) do
    change = change_at(project(), :build)
    agent_finishes(change, Map.put(files, "changes/0001/build.md", @plan))
  end

  defp planned_with_code do
    change = planned()
    {:ok, :approved} = approve(change, :build)
    agent_finishes(change, %{"app.py" => "mine"})
  end

  test "a stage starts only after its branch contains the latest main" do
    change = agent_finishes(change(project()), %{"changes/0001/intent.md" => "# I"})
    main = main_moves(change)
    assert {:ok, :approved} = approve(change, :intent)

    assert %{stage: :rebase} = Runs.active(change)
    Runs.start_queued()
    assert [%{sandbox: false}] = Cluster.desired().runs
    change = rebase_finishes(change)
    assert change.base_commit == main
    assert change.rebase == nil
    assert approved(change) == [:intent]

    {run, _token} = start_run(change)
    assert describe(run).stage == :spec
    assert describe(run).base == change.head_commit
    assert [%{sandbox: true}] = Cluster.desired().runs
  end

  test "a stage starts at once when main has not moved" do
    change = agent_finishes(change(project()), %{"changes/0001/intent.md" => "# I"})
    {:ok, :approved} = approve(change, :intent)
    assert Runs.active(change).stage == :spec
  end

  test "a rebase with conflicts stops the stage until they are resolved" do
    change = agent_finishes(change(project()), %{"changes/0001/intent.md" => "# I", "a" => "1"})
    main_moves(change, %{"a" => "2"})
    {:ok, :approved} = approve(change, :intent)
    {run, _token} = start_run(change)
    :ok = run_ends(run, conflicts: true)

    assert %{stage: :conflicts} = Runs.active(change)
    {run, _token} = start_run(change)
    :ok = run_ends(run, state: :failed, error: "Which one is right?")

    # The agent gave up, so a person has to say something, and the spec still waits.
    assert [%{gate: nil, run: %{state: :failed, error: "Which one" <> _}}] = Inbox.list()
    :ok = Changes.instruct(actor(), reload(change), "Keep both")
    {run, _token} = start_run(change)
    assert %{stage: :conflicts, instructions: [%{text: "Keep both"}]} = describe(run)
    run_ends(run, state: :interrupted)
    :ok = Changes.continue(actor(), reload(change))

    change = rebase_finishes(change, %{"a" => "both"})
    assert Runs.active(change).stage == :spec
    assert approved(change) == [:intent]
    assert Changes.gates(change).intent == :approved
  end

  test "a Build approval counts after a clean rebase, for the commit that the person saw" do
    change = planned()
    seen = change.head_commit
    main_moves(change)
    assert {:ok, :rebasing} = Changes.approve(actor(:developer), change, :build, seen)
    assert Changes.gates(change).build == :waiting
    assert [_intent, _spec] = Changes.approvals(change)

    change = rebase_finishes(change)
    assert change.head_commit != seen
    assert approved(change) == [:build, :intent, :spec]

    assert [_, _, %{gate: :build, commit: ^seen, person: %{username: "dev"}}] =
             Changes.approvals(change)

    # The code starts from the rebased plan, and nothing asks for the same approval again.
    {run, _token} = start_run(change)
    assert %{stage: :code, base: base} = describe(run)
    assert base == change.head_commit
    change = agent_finishes_code(change, run)
    assert Changes.gates(change).build == :approved
  end

  defp agent_finishes_code(change, run) do
    commit = Fake.push(repo(), "changes/0001", %{"app.py" => "mine"})
    :ok = run_ends(run, pushed: commit)
    reload(change)
  end

  for path <- ["app.py", "later.py"] do
    test "a Build approval does not count if main touched #{path}, which the plan lists" do
      change = planned(%{"app.py" => "mine"})
      main_moves(change, %{unquote(path) => "theirs"})
      {:ok, :rebasing} = approve(change, :build)
      change = rebase_finishes(change)
      assert approved(change) == [:intent, :spec]
      assert length(Changes.approvals(change)) == 2
      # The agent checks the plan first, and the code is still there.
      assert Changes.gates(change).build == :closed
      assert Fake.files(change.head_commit)["app.py"] == "mine"
      {run, _token} = start_run(change)
      assert describe(run).stage == :build
      :ok = run_ends(run, pushed: change.head_commit)
      assert Changes.gates(change).build == :waiting

      # Main has not moved since, so this approval counts at once and starts the code.
      assert {:ok, :approved} = approve(reload(change), :build)
      assert Runs.active(change).stage == :code
      change = agent_finishes(change, %{"app.py" => "both"})
      assert approved(change) == [:build, :intent, :spec]
    end
  end

  test "a Build approval is lost if a commit arrives while the rebase waits" do
    change = planned()
    main_moves(change)
    {:ok, :rebasing} = approve(change, :build)
    {run, _token} = start_run(change)
    Fake.push(repo(), "changes/0001", %{"app.py" => "sneaked in"})
    Changes.enqueue_sync(change)
    run_jobs()
    :ok = run_ends(run, pushed: Fake.rebase(repo(), "changes/0001"))
    assert approved(change) == [:intent, :spec]
    assert Runs.active(change) == nil
    assert Changes.gates(change).build == :waiting
  end

  test "it makes no difference whether GitHub or the runner reports a rebase first" do
    change = planned()
    main_moves(change)
    {:ok, :rebasing} = approve(change, :build)
    {run, _token} = start_run(change)
    commit = Fake.rebase(repo(), "changes/0001")
    Changes.enqueue_sync(change)
    run_jobs()
    assert reload(change).head_commit == commit
    assert Changes.gates(change).build == :waiting
    :ok = run_ends(run, pushed: commit)
    assert approved(change) == [:build, :intent, :spec]
    assert Runs.active(change).stage == :code
  end

  test "a pull request opens only from a branch that contains the latest main" do
    change = planned_with_code()
    main_moves(change)
    run_jobs()
    assert reload(change).pull_number == nil
    assert Runs.active(change).stage == :rebase
    change = rebase_finishes(change)
    assert Runs.active(change) == nil
    run_jobs()
    assert %{pull_state: :open} = reload(change)
    assert approved(change) == [:build, :intent, :spec]
  end

  test "a rebase that reopens Build keeps the code, and the pull request waits for the new plan" do
    change = planned_with_code()
    main_moves(change, %{"app.py" => "theirs"})
    run_jobs()
    change = rebase_finishes(change)
    run_jobs()
    change = reload(change)
    assert Fake.files(change.head_commit)["app.py"] == "mine"
    assert change.pull_number == nil

    assert states(change) |> Map.take([:intent, :spec, :build]) ==
             %{intent: :approved, spec: :approved, build: :closed}

    assert Runs.active(change).stage == :build
  end

  test "rebases and conflict fixes ignore the limit on active runs" do
    project = project()
    limits = %{monthly_microdollars: 20_000_000, active_runs: 1, site_size: :small, replicas: 1}
    :ok = Projects.set_limits(actor(), project, limits)
    change = agent_finishes(change(project), %{"changes/0001/intent.md" => "# I", "a" => "1"})
    main_moves(change, %{"a" => "2"})
    [busy, waiting] = for n <- 1..2, do: change(project, "Other #{n}")
    Runs.start_queued()

    {:ok, :approved} = approve(change, :intent)
    {run, _token} = start_run(change)
    assert run.stage == :rebase
    :ok = run_ends(run, conflicts: true)
    {run, _token} = start_run(change)
    assert run.stage == :conflicts

    # The other runs are neither held up nor let in by them.
    assert Runs.active(busy).state == :starting
    assert Runs.active(waiting).state == :queued
    :ok = Runs.stop(actor(), Runs.active(busy))
    Runs.start_queued()
    assert Runs.active(waiting).state == :starting
  end

  test "a rebase goes ahead when the spending limit is reached, and a conflict fix does not" do
    project = project()
    change = agent_finishes(change(project), %{"changes/0001/intent.md" => "# I"})
    main_moves(change)
    {:ok, :approved} = approve(change, :intent)
    limits = %{monthly_microdollars: 0, active_runs: 3, site_size: :small, replicas: 1}
    :ok = Projects.set_limits(actor(), project, limits)
    {run, _token} = start_run(change)
    :ok = run_ends(run, conflicts: true)
    Runs.start_queued()
    assert %{stage: :conflicts, state: :over_budget} = Runs.latest(change)
  end

  test "an instruction during a rebase reaches the next run that has an agent" do
    change = agent_finishes(change(project()), %{"changes/0001/intent.md" => "# I"})
    main_moves(change)
    {:ok, :approved} = approve(change, :intent)
    {run, _token} = start_run(change)
    :ok = Changes.instruct(actor(:developer), change, "Mention the footer")
    assert describe(run).instructions == []
    rebase_finishes_of(run)
    {run, _token} = start_run(change)
    assert %{stage: :spec, instructions: [%{text: "Mention the footer"}]} = describe(run)
  end

  defp rebase_finishes_of(run),
    do: :ok = run_ends(run, pushed: Fake.rebase(repo(), "changes/0001"))

  test "a run that continues a stage does not rebase, however it starts" do
    change = agent_finishes(change(project()), %{"changes/0001/intent.md" => "# I"})
    main_moves(change)
    commit = change.head_commit
    {:ok, :rejected} = Changes.reject(actor(), change, :intent, commit, "Shorter")
    {run, _token} = start_run(change)
    assert %{stage: :intent, base: ^commit} = describe(run)
    :ok = run_ends(run, state: :interrupted)
    :ok = Changes.continue(actor(), change)
    {run, _token} = start_run(change)
    assert %{stage: :intent, base: ^commit} = describe(run)
    :ok = run_ends(run, state: :interrupted)
    :ok = Changes.instruct(actor(), change, "Go on")
    assert Runs.active(change).stage == :intent
  end

  test "an interrupted rebase waits for a person and starts again" do
    change = agent_finishes(change(project()), %{"changes/0001/intent.md" => "# I"})
    main_moves(change)
    {:ok, :approved} = approve(change, :intent)
    {run, _token} = start_run(change)
    report(runs: [%{id: run.id, sandbox: "none", runner: "ended"}])
    assert [%{run: %{state: :interrupted, stage: :rebase}}] = Inbox.list()
    :ok = Changes.continue(actor(), reload(change))
    change = rebase_finishes(change)
    assert Runs.active(change).stage == :spec
  end

  describe "a branch that a person moves" do
    # All five gates are approved, so each move shows exactly which ones it reopens.
    setup do
      change = planned_with_code()
      Repo.update_all(Pumphouse.Changes.Gate, set: [state: :approved])
      %{change: change}
    end

    defp move(change, commit) do
      {:ok, change} = Branch.moved(change, commit)
      approved(change)
    end

    @all Enum.sort(@names)
    @before_build [:intent, :spec]
    @before_test [:build, :intent, :spec]

    test "without a rebase", %{change: change} do
      assert move(change, Fake.push(repo(), "changes/0001", %{"b" => "1"})) == @before_test
    end

    test "by editing the plan", %{change: change} do
      commit = Fake.push(repo(), "changes/0001", %{"changes/0001/build.md" => "new"})
      assert move(change, commit) == @before_build
    end

    test "by a clean rebase", %{change: change} do
      main_moves(change)
      assert move(change, Fake.rebase(repo(), "changes/0001")) == @all
    end

    test "by a rebase onto a main that touched its files", %{change: change} do
      main_moves(change, %{"later.py" => "theirs"})
      assert move(change, Fake.rebase(repo(), "changes/0001")) == @before_build
    end

    test "by a rebase with other work in it", %{change: change} do
      main_moves(change)
      commit = Fake.rebase(repo(), "changes/0001", %{"app.py" => "changed"})
      assert move(change, commit) == @before_test
    end

    test "by a rebase that edits the spec", %{change: change} do
      main_moves(change, %{"app.py" => "theirs"})
      commit = Fake.rebase(repo(), "changes/0001", %{"changes/0001/spec.md" => "new"})
      assert move(change, commit) == [:intent]
    end

    test "by a rebase that GitHub cannot list", %{change: change} do
      main_moves(change)
      commit = Fake.rebase(repo(), "changes/0001")
      Fake.too_many_files()
      assert move(change, commit) == @before_build
    end
  end
end
