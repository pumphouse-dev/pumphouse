defmodule Pumphouse.ReviewsTest do
  use Pumphouse.Case
  alias Pumphouse.{Changes, Inbox, Projects, Reviews, Runs}

  defp approve(change, gate), do: Changes.approve(actor(), change, gate, change.head_commit)
  defp repo, do: Projects.get("shop").github_repo_id

  defp describe(run) do
    {:ok, described} = Runs.describe(run, true)
    described
  end

  defp stages(change), do: change |> Runs.list() |> Enum.reverse() |> Enum.map(& &1.stage)

  test "a review starts by itself when the pull request opens, and is told only the commit" do
    change = change_with_pull(project())
    assert %{stage: :review, person_id: nil} = Runs.active(change)
    {run, _token} = start_run(change)
    described = describe(run)
    assert %{stage: :review, title: "", history: nil, instructions: [], findings: []} = described
    assert described.base == change.head_commit
  end

  test "a review waits until the run that pushed has finished" do
    change = change_at(project(), :code)
    {run, _token} = start_run(change)
    commit = Fake.push(repo(), "changes/0001", %{"app.py" => "half"})
    :ok = run_ends(run, state: :running, pushed: commit)
    run_jobs()
    assert Runs.active(change).id == run.id
    assert reload(change).pull_number == nil
  end

  test "findings lead to one fix pass, and its work is reviewed again, without a person" do
    change = change_with_pull(project()) |> ci_passes()
    change = review_finishes(change, [:minor, :major, :moderate])
    assert Changes.gates(change).test == :closed

    assert %{stage: :code, person_id: nil} = Runs.active(change)
    {run, _token} = start_run(change)

    assert Enum.map(describe(run).findings, & &1.severity) == [:major, :moderate, :minor]
    :ok = run_ends(run, pushed: Fake.push(repo(), "changes/0001", %{"app.py" => "fixed"}))
    run_jobs()

    # The gate stays closed until the new commit has everything that it needs.
    change = ci_passes(change)
    assert Changes.gates(change).test == :closed
    assert {:error, _} = approve(change, :test)
    assert Runs.active(change).stage == :review

    change = review_finishes(change, [:minor, :major])
    assert Runs.active(change) == nil
    assert Changes.gates(change).test == :waiting
    assert [%{gate: :test, run: nil}] = Inbox.list()
    assert Enum.map(Reviews.current(change).findings, & &1.severity) == [:major, :minor]
    assert stages(change) == [:intent, :spec, :build, :code, :review, :code, :review]

    # What is left does not start anything, whatever else happens.
    Changes.enqueue_sync(change)
    run_jobs()
    assert Runs.active(change) == nil
    assert {:ok, :approved} = approve(change, :test)
  end

  test "a fix pass that changes nothing needs no second review" do
    change = change_with_pull(project()) |> ci_passes() |> review_finishes([:minor])
    {run, _token} = start_run(change)
    :ok = run_ends(run, pushed: change.head_commit)
    run_jobs()
    assert Runs.active(change) == nil
    assert Changes.gates(change).test == :waiting
  end

  test "a review without findings opens the Test gate once the other checks are done" do
    change = change_with_pull(project()) |> review_finishes()
    assert Runs.active(change) == nil
    assert Changes.gates(change).test == :closed
    change = ci_passes(change)
    assert Changes.gates(change).test == :waiting

    # A later push closes the gate again and is reviewed.
    Fake.push(repo(), "changes/0001", %{"app.py" => "again"})
    Changes.enqueue_sync(change)
    run_jobs()
    assert Changes.gates(change).test == :closed
    assert Runs.active(change).stage == :review
    change = change |> review_finishes() |> ci_passes()
    assert {:ok, :approved} = approve(change, :test)
    assert Changes.gates(change).pull_request == :waiting

    # The approval itself is lost to a push as well.
    Fake.push(repo(), "changes/0001", %{"app.py" => "and again"})
    Changes.enqueue_sync(change)
    run_jobs()
    assert %{build: :approved, test: :closed, pull_request: :closed} = Changes.gates(change)
  end

  for state <- [:failed, :interrupted, :over_budget] do
    test "a review that ends as #{state} does not count, and waits for a person" do
      change = change_with_pull(project()) |> ci_passes()
      {run, _token} = start_run(change)
      :ok = run_ends(run, state: unquote(state), error: "No.")
      assert Changes.gates(change).test == :closed
      assert {:error, _} = approve(reload(change), :test)
      assert [%{gate: nil, run: %{stage: :review, state: unquote(state)}}] = Inbox.list()

      Changes.enqueue_sync(change)
      run_jobs()
      assert Runs.active(change) == nil

      # It starts over from the beginning.
      :ok = Changes.continue(actor(), change)
      assert Runs.active(change).stage == :review
      change = review_finishes(change)
      assert Changes.gates(change).test == :waiting
      assert Inbox.list() |> hd() |> Map.fetch!(:run) == nil
    end

    test "a fix pass that ends as #{state} keeps the gate closed until it is done" do
      change = change_with_pull(project()) |> ci_passes() |> review_finishes([:major])
      {run, _token} = start_run(change)
      :ok = run_ends(run, state: unquote(state), error: "No.")
      run_jobs()
      assert Runs.active(change) == nil
      assert Changes.gates(change).test == :closed
      assert {:error, _} = approve(reload(change), :test)
      assert [%{gate: nil, run: %{stage: :code}}] = Inbox.list()

      # Whatever starts the next build run, it still gets the findings.
      if unquote(state) == :failed,
        do: :ok = Changes.instruct(actor(), change, "Try again"),
        else: :ok = Changes.continue(actor(), change)

      {run, _token} = start_run(change)
      assert [%{severity: :major}] = describe(run).findings
    end
  end

  test "a review that ends without a result counts as failed" do
    change = change_with_pull(project())
    {run, _token} = start_run(change)
    :ok = run_ends(run)
    assert %{state: :failed} = Runs.latest(change)
    assert Reviews.current(change) == nil
  end

  test "an instruction sent during a review is shown as waiting until a code run gets it" do
    change = change_with_pull(project()) |> ci_passes()
    {review, _token} = start_run(change)
    path = "/projects/shop/changes/0001"
    {:ok, page, _html} = live(signed_in(), path)
    {:ok, run_page, _html} = live(signed_in(), "#{path}/runs/#{review.id}")
    refute render(page) =~ "Waiting for the next run"
    page |> form("#instruct", %{"text" => "Add the <b>date</b>"}) |> render_submit()

    for view <- [page, run_page] do
      html = render(view)
      assert html =~ "Add the &lt;b&gt;date&lt;/b&gt;"
      assert html =~ "Waiting for the next run"
    end

    change = review_finishes_of(change, review)
    assert %{stage: :code} = run = Runs.active(change)
    refute render(page) =~ "Waiting for the next run"
    refute render(run_page) =~ "Waiting for the next run"
    {:ok, _view, html} = live(signed_in(), "#{path}/runs/#{run.id}")
    assert html =~ "Add the &lt;b&gt;date&lt;/b&gt;"
  end

  test "a review of a commit that is no longer the latest is replaced" do
    change = change_with_pull(project())
    {run, _token} = start_run(change)
    Fake.push(repo(), "changes/0001", %{"app.py" => "newer"})
    Changes.enqueue_sync(change)
    run_jobs()
    assert Repo.reload(run).state == :stopped
    change = reload(change)
    {next, _token} = start_run(change)
    assert %{stage: :review, base: base} = describe(next)
    assert base == change.head_commit
  end

  test "only the findings of a review reach the history that later runs read" do
    change = change_with_pull(project()) |> ci_passes()
    {run, _token} = start_run(change)
    event = %Protocol.RunEvent{sequence: 1, kind: :message, text: "I wonder"}
    :ok = run_ends(run, state: :running, events: [event])
    change = review_finishes_of(change, run)
    :ok = Changes.instruct(actor(), change, "Go on")
    {run, _token} = start_run(change)
    history = describe(run).history
    assert history =~ "minor, app.py: Tiny Really"
    refute history =~ "I wonder"
  end

  defp review_finishes_of(change, run) do
    finding = %Protocol.Finding{
      severity: :minor,
      path: "app.py",
      summary: "Tiny",
      detail: "Really"
    }

    :ok = run_ends(run, findings: [finding])
    reload(change)
  end

  test "rejecting the Test gate sends the comment to a build run" do
    change = change_with_pull(project()) |> ci_passes() |> review_finishes()
    {:ok, :rejected} = Changes.reject(actor(), change, :test, change.head_commit, "It is ugly")
    assert Changes.gates(change).test == :closed
    {run, _token} = start_run(change)
    assert %{stage: :code, instructions: [%{text: "It is ugly"}], findings: []} = describe(run)
  end

  test "a review counts toward the limits on spending and active runs" do
    project = project()
    change = change_with_pull(project)
    limits = %{monthly_microdollars: 0, active_runs: 1, site_size: :small, replicas: 1}
    :ok = Projects.set_limits(actor(), project, limits)
    Runs.start_queued()
    assert %{stage: :review, state: :over_budget} = Runs.latest(change)
  end
end
