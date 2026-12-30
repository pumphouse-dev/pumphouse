defmodule Pumphouse.ClosingTest do
  use Pumphouse.Case
  alias Pumphouse.{Changes, History, Inbox, Projects, Runs}
  alias Pumphouse.Changes.{Change, Collisions, OpenPull}
  alias Pumphouse.Releases.Environment

  defp close(change, who \\ :owner), do: Changes.close(actor(who), change, Change.label(change))
  defp repo, do: Projects.get("shop").github_repo_id
  defp pull(change), do: Fake.repo(repo()).pulls[Change.branch(change)]

  # The controller removes what the app asks it to.
  defp removed(change),
    do: report(previews: [%{project: "shop", change: Change.label(change), state: "removed"}])

  test "closing stops the run, closes the pull request, and removes the preview and image" do
    project = project()
    change = project |> change_with_pull() |> ci_passes()
    {run, token} = start_run(change)
    :ok = close(change, :developer)
    assert %{state: :stopped} = Runs.get(change, run.id)
    assert Runs.authenticate(token) == :error
    assert reload(change).state == :closing
    assert Inbox.list() == []

    run_jobs()
    assert pull(change).state == :closed
    assert %{state: :closing, pull_state: :closed, preview: %{state: :removing}} = reload(change)
    assert [%{closed: ["0001"], previews: []}] = Pumphouse.Cluster.desired().projects
    run_jobs()
    assert reload(change).state == :closing

    removed(change)
    run_jobs()
    assert %{state: :closed, close_error: nil} = change = reload(change)
    assert Runs.active(change) == nil
    # The branch is kept, so the change's files can still be read.
    assert Fake.repo(repo()).branches["changes/0001"] == change.head_commit

    assert %{person: %{username: "dev"}, inserted_at: %DateTime{}} =
             Enum.find(History.for_project(project.id), &(&1.action == "Closed the change"))

    assert change(project, "Next").number == 2
  end

  test "each step that fails is tried again, and the change is shown as being closed until then" do
    change = project() |> change_with_pull() |> ci_passes()
    :ok = close(change)

    for function <- [:find_pull, :close_pull] do
      Fake.fail(function)
      run_jobs()
      assert %{state: :closing, close_error: "GitHub answered 500"} = reload(change)
      {:ok, _view, html} = live(viewer(), "/projects/shop/changes/0001")
      assert html =~ "Being closed"
      assert html =~ "GitHub answered 500"
    end

    # The controller cannot remove the preview at first.
    run_jobs()
    digest = reload(change).preview.digest
    failed = %{project: "shop", change: "0001", digest: digest, state: "failed", error: "No"}
    report(previews: [failed])
    run_jobs()
    assert %{state: :closing, preview: %{state: :removing}} = reload(change)
    removed(change)
    run_jobs()
    assert %{state: :closed, close_error: nil} = reload(change)
  end

  test "a change that never had a pull request also leaves no image behind" do
    change = change_at(project(), :spec)
    :ok = close(change)
    run_jobs()
    assert pull(change) == nil
    assert reload(change).preview.state == :removing
    removed(change)
    run_jobs()
    assert reload(change).state == :closed

    # CI was still running, and publishes one more.
    ci_passes(change)
    assert reload(change).preview.state == :removing
    assert reload(change).state == :closed
  end

  test "a pull request that opens at the same moment is closed again" do
    change = change_with_pull(project())
    Fake.set_pull(repo(), "changes/0001", nil)
    fields = [pull_state: nil, pull_number: nil]
    Repo.update_all(where(Change, id: ^change.id), set: fields)
    Runs.finish(Runs.active(change), :stopped, nil)
    test = self()

    # Closing happens while GitHub is asked whether the branch is behind.
    Fake.before(:open_pull, fn ->
      Repo.update_all(where(Change, id: ^change.id), set: [state: :closing])
      send(test, :closed)
    end)

    :ok = OpenPull.perform(%Oban.Job{args: %{"change_id" => change.id}})
    assert_received :closed
    assert pull(change).state == :closed
  end

  test "a change that merges or has merged cannot be closed" do
    change = project() |> change_with_pull() |> ci_passes() |> review_finishes() |> approve_all()
    save = &Repo.update_all(where(Change, id: ^change.id), set: [state: &1])
    save.(:merging)
    assert close(change) == {:error, "The change is being merged."}
    save.(:open)
    run_jobs()
    assert reload(change).state == :merged
    assert close(change) == {:error, "The change has already merged."}
    assert reload(change).state == :merged
    refute has_close_form?()
  end

  defp has_close_form? do
    {:ok, view, _html} = live(signed_in(), "/projects/shop/changes/0001")
    has_element?(view, "#close")
  end

  test "closing has to be confirmed, only developers can do it, and it happens once" do
    change = change(project())
    assert Changes.close(actor(:viewer), change, "0001") == {:error, :forbidden}
    assert {:error, "Confirm" <> _} = Changes.close(actor(), change, "")
    assert {:error, "Confirm" <> _} = Changes.close(actor(), change, "0002")
    assert reload(change).state == :open
    :ok = close(change)
    assert close(change) == {:error, "The change is being closed."}
    assert Changes.instruct(actor(), change, "x") == {:error, "The change is being closed."}
    assert Changes.continue(actor(), change) == {:error, "The change is being closed."}
    assert Runs.active(change) == nil
  end

  test "collision warnings clear when a change closes" do
    project = project()
    one = change_with_pull(project)
    two = change(project, "Same file")
    plan = "# b\n\n## Files\n\n- `app.py`\n"
    Fake.push(repo(), "changes/0002", %{"changes/0002/build.md" => plan})
    Changes.enqueue_sync(two)
    run_jobs()
    assert %{1 => _} = Collisions.of(reload(two))
    :ok = close(one)
    assert Collisions.of(reload(two)) == %{}
  end

  test "a developer closes a change in the browser, and everyone can still read it" do
    project() |> change_with_pull() |> ci_passes() |> review_finishes([:major])
    {:ok, page, _html} = live(developer(), "/projects/shop/changes/0001")
    page |> form("#close") |> render_submit()
    assert render(page) =~ "Confirm that you want to close this change."
    page |> form("#close", %{"confirm" => "0001"}) |> render_submit()
    assert render(page) =~ "Being closed"
    refute has_element?(page, "#close")
    refute has_element?(page, "#instruct")
    run_jobs()
    Repo.update_all(Environment, set: [state: :removed])
    run_jobs()

    for path <- ["", "/intent", "/comments", "/approvals", "/runs", "/reviews", "/preview"] do
      html = viewer() |> get("/projects/shop/changes/0001" <> path) |> html_response(200)
      refute html =~ "Needs a decision"
    end

    assert viewer() |> get("/projects/shop/changes") |> html_response(200) =~ "Closed"
    assert viewer() |> get("/projects/shop/history") |> html_response(200) =~ "Closed the change"
  end
end
