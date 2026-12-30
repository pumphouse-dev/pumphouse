defmodule Pumphouse.FailuresTest do
  use Pumphouse.Case
  alias Pumphouse.{Changes, CI, History, Inbox, Runs}
  alias Pumphouse.Changes.{Change, Failure}

  setup do: %{change: change_with_pull(project())}

  defp waiting, do: for(item <- Inbox.list(), item.failure, do: item.failure.kind)
  defp repo(change), do: change.project.github_repo_id
  defp actions(change), do: for(entry <- History.for_project(change.project_id), do: entry.action)

  test "a failure waits in the inbox with its error and starts nothing by itself", %{
    change: change
  } do
    Fake.set_log("Job: check\n##[error]1 test failed")
    change = change |> review_finishes() |> ci_fails()
    run_jobs()
    Changes.enqueue_sync(change)
    run_jobs()

    assert [%{failure: %{kind: :ci, commit: commit, error: error}, gate: nil}] = Inbox.list()
    assert commit == change.head_commit

    assert error ==
             "One of the project's own commands failed in CI.\n\nJob: check\n##[error]1 test failed"

    assert Runs.active(change) == nil
    assert Runs.latest(change).stage == :review
  end

  test "a CI run that ends without reporting a result counts as failed", %{change: change} do
    change = review_finishes(change)
    Fake.set_ci(repo(change), change.head_commit, %{id: 5, completed: false})
    Changes.enqueue_sync(change)
    run_jobs()
    assert waiting() == []

    Fake.set_ci(repo(change), change.head_commit, %{id: 5, completed: true})
    Changes.enqueue_sync(change)
    run_jobs()
    assert [%{failure: %{error: "CI ended without reporting a result." <> _}}] = Inbox.list()
    assert {:error, _} = Changes.approve(actor(), change, :test, change.head_commit)
  end

  test "a failed preview waits in the same way", %{change: change} do
    change = change |> review_finishes() |> ci_passes()
    assert Changes.gates(change).test == :waiting

    report(
      previews: [
        %{
          project: "shop",
          change: "0001",
          digest: change.preview.digest,
          state: "failed",
          error: "It did not listen on port 8080."
        }
      ]
    )

    assert [%{gate: nil, failure: %{kind: :preview, error: error}}] = Inbox.list()
    assert error == "It did not listen on port 8080."
    :ok = Changes.send_failure(actor(), change, change.head_commit)
    {run, _token} = start_run(change)
    {:ok, %{instructions: [%{text: text}]}} = Runs.describe(run, true)
    assert text =~ "The preview failed"
    assert text =~ "port 8080"
  end

  test "an error and an instruction sent during a review reach the same build run", %{
    change: change
  } do
    change = ci_fails(change)
    {review, _token} = start_run(change)
    assert review.stage == :review
    :ok = Changes.send_failure(actor(:developer), change, change.head_commit)
    :ok = Changes.instruct(actor(), change, "Use blue")
    assert Runs.active(change).id == review.id
    {:ok, described} = Runs.describe(review, true)
    assert described.instructions == []

    :ok = run_ends(review, findings: [])
    {run, _token} = start_run(change)
    assert run.stage == :code
    {:ok, %{instructions: [error, blue]}} = Runs.describe(run, true)
    assert %{author: "dev", text: "CI failed for commit " <> _} = error
    assert %{author: "owner", text: "Use blue"} = blue
  end

  test "two people cannot send the same failure, and a viewer cannot send one", %{change: change} do
    change = change |> review_finishes() |> ci_fails()
    commit = change.head_commit
    assert Changes.send_failure(actor(:viewer), change, commit) == {:error, :forbidden}
    assert CI.rerun(actor(:viewer), change) == {:error, :forbidden}
    assert {:error, _} = Changes.send_failure(actor(), change, String.duplicate("a", 40))
    :ok = Changes.send_failure(actor(:developer), change, commit)
    assert waiting() == []
    assert {:error, _} = Changes.send_failure(actor(), change, commit)
    {run, _token} = start_run(change)
    assert [%{person: %{username: "dev"}}] = Runs.instructions(run)
    assert "Sent the failure to the agent" in actions(change)

    # An agent that changes nothing has not fixed anything.
    {:ok, _described} = Runs.describe(run, true)
    :ok = run_ends(run)
    assert waiting() == [:ci]
  end

  test "a failure on an old commit is dropped", %{change: change} do
    change = change |> review_finishes() |> ci_fails()
    assert waiting() == [:ci]
    old = change.head_commit
    Fake.push(repo(change), Change.branch(change), %{"app.py" => "better"})
    Changes.enqueue_sync(change)
    run_jobs()
    assert waiting() == []
    assert {:error, _} = Changes.send_failure(actor(), change, old)

    # So is one that arrives late.
    late = %Protocol.CiResult{commit: old, check: :failure, image: :skipped, publish: :skipped}
    :ok = CI.record(change.project, change, late, 77)
    assert waiting() == []
  end

  test "CI runs again for the same commit, and an old attempt cannot end the new one", %{
    change: change
  } do
    change = change |> review_finishes() |> ci_fails(5)
    Fake.set_ci(repo(change), change.head_commit, %{id: 5, completed: true})
    :ok = CI.rerun(actor(:developer), change)
    assert {:rerun, [repo(change), 5]} in Fake.calls()
    assert CI.result(change).state == :running
    assert waiting() == []
    assert {:error, "Nothing has failed" <> _} = CI.rerun(actor(), change)
    assert "Ran CI again" in actions(change)

    Changes.enqueue_sync(change)
    run_jobs()
    assert %{state: :running, error: nil} = CI.result(change)

    Fake.set_ci(repo(change), change.head_commit, %{id: 5, attempt: 2, completed: true})
    Changes.enqueue_sync(change)
    run_jobs()
    assert waiting() == [:ci]

    change = ci_passes(change)
    assert %{state: :passed, error: nil} = CI.result(change)
    assert Changes.gates(change).test == :waiting
  end

  test "output that is read late is not added to a newer result", %{change: change} do
    change = change |> review_finishes() |> ci_fails(5)
    old = CI.result(change)
    Fake.set_ci(repo(change), change.head_commit, %{id: 5, completed: true})
    :ok = CI.rerun(actor(), change)
    :ok = CI.failed_because(old, "old output")
    assert CI.result(change).error == nil
    assert Failure.of(change) == nil
  end

  test "a developer sends a failure from the inbox, and runs CI again from the change", %{
    change: change
  } do
    Fake.set_log("<script>alert(1)</script>")
    change = change |> review_finishes() |> ci_fails(5)
    run_jobs()
    Fake.set_ci(repo(change), change.head_commit, %{id: 5, completed: true})

    {:ok, page, html} = live(viewer(), "/projects/shop/changes/0001")
    assert html =~ "CI failed for the latest commit"
    refute html =~ "<script>alert"
    refute has_element?(page, "button", "Send to agent")

    browser = developer()
    {:ok, inbox, _html} = live(browser, "/approvals")
    {:ok, page, _html} = live(browser, "/projects/shop/changes/0001")
    page |> element("button", "Run CI again") |> render_click()
    refute render(inbox) =~ "CI failed"
    change = ci_fails(change, 5)
    inbox |> element("button", "Send to agent") |> render_click()
    assert Runs.active(change).stage == :code
    refute has_element?(page, "button", "Send to agent")
  end
end
