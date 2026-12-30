defmodule Pumphouse.MergingTest do
  use Pumphouse.Case
  alias Pumphouse.{Changes, History, Inbox, Projects, Reviews, Runs}
  alias Pumphouse.Changes.{Change, Merge}
  alias Pumphouse.CI.Result

  defp checked(project, files \\ %{"app.py" => "mine"}),
    do: project |> change_with_pull(files) |> ci_passes() |> review_finishes()

  defp approve(change, gate, commit \\ nil),
    do: Changes.approve(actor(), change, gate, commit || change.head_commit)

  defp repo, do: Projects.get("shop").github_repo_id
  defp main, do: Fake.repo(repo()).branches["main"]
  defp count(function), do: Enum.count(Fake.calls(), &(elem(&1, 0) == function))
  defp save(change, fields), do: Repo.update_all(where(Change, id: ^change.id), set: fields)

  # Runs only the merge job, so the test decides what happens around it.
  defp merge(project), do: Merge.perform(%Oban.Job{args: %{"project_id" => project.id}})

  # A second change on another file, up to an open pull request.
  defp second(project, files) do
    change = change(project, "Another page")
    path = "changes/#{Change.label(change)}"

    change =
      Enum.reduce([:intent, :spec, :build], change, fn stage, change ->
        text = "# #{stage}\n\n## Files\n\n- `#{files |> Map.keys() |> hd()}`\n"
        change = agent_finishes(change, %{"#{path}/#{stage}.md" => text})
        {:ok, :approved} = approve(change, stage)
        reload(change)
      end)

    change = agent_finishes(change, files)
    run_jobs()
    change |> ci_passes() |> review_finishes()
  end

  test "an approved change merges, and both of its commits are recorded" do
    change = checked(project())
    assert [%{gate: :test}] = Inbox.list()
    {:ok, :approved} = approve(change, :test)
    assert [%{gate: :pull_request}] = Inbox.list()
    run_jobs()
    assert reload(change).state == :open
    assert count(:merge_pull) == 0

    {:ok, :approved} = approve(change, :pull_request)
    assert Inbox.list() == []
    run_jobs()

    change = reload(change)
    assert %{state: :merged, merged_commit: merged, head_commit: approved} = change
    assert merged == main()
    assert merged != approved
    assert Fake.files(merged)["app.py"] == "mine"
    assert change.preview.state == :removing
    assert {:merge_pull, [repo(), change.pull_number, approved]} in Fake.calls()

    assert %{commit: ^merged, detail: detail} =
             Enum.find(History.for_project(change.project_id), &(&1.action =~ "Merged"))

    assert detail =~ approved

    assert for(a <- Changes.approvals(change), a.gate == :pull_request, do: a.commit) == [
             approved
           ]
  end

  test "nothing more happens to a change that has merged" do
    change = project() |> checked() |> approve_all()
    old = change
    run_jobs()
    refused = {:error, "The change has already merged."}
    assert Changes.instruct(actor(), old, "More") == refused
    assert Changes.continue(actor(), old) == refused
    assert Changes.reject(actor(), old, :pull_request, old.head_commit, "No") == refused
    assert Runs.active(change) == nil
    Changes.enqueue_sync(change)
    run_jobs()
    assert reload(change).state == :merged
    assert count(:merge_pull) == 1
  end

  test "a change does not merge while any condition is missing" do
    project = project()
    change = project |> checked() |> approve_all()
    commit = change.head_commit
    assert Merge.progress(reload(change)) == :ready
    results = where(Result, commit: ^commit)
    previews = where(Pumphouse.Releases.Environment, change_id: ^change.id)
    reviews = where(Reviews.Review, change_id: ^change.id)

    gates = fn name ->
      where(Pumphouse.Changes.Gate, change_id: ^change.id, name: ^name)
    end

    missing =
      [
        {results, [state: :running], [state: :passed]},
        {results, [state: :failed], [state: :passed]},
        {results, [state: :unreported], [state: :passed]},
        {previews, [state: :pending], [state: :healthy]},
        {previews, [digest: "sha256:old"], [digest: change.preview.digest]},
        {reviews, [completed_at: nil], [completed_at: DateTime.utc_now()]},
        {reviews, [commit: "old"], [commit: commit]},
        {where(Change, id: ^change.id), [rebase: :needed], [rebase: nil]},
        {where(Change, id: ^change.id), [pull_state: :closed], [pull_state: :open]}
      ] ++
        for name <- [:intent, :spec, :build, :test, :pull_request],
            state <- [:closed, :waiting],
            do: {gates.(name), [state: state], [state: :approved]}

    for {query, broken, whole} <- missing do
      {1, _} = Repo.update_all(query, set: broken)
      assert Merge.progress(reload(change)) != :ready, inspect(broken)
      assert merge(project) == :ok
      assert reload(change).state == :open, inspect(broken)
      {1, _} = Repo.update_all(query, set: whole)
    end

    assert count(:merge_pull) == 0
    assert count(:report_ready) == 0
    assert :ok = merge(project)
    assert reload(change).state == :merged
  end

  test "someone who asks for more work after approving stops the merge" do
    change = project() |> checked() |> approve_all()
    :ok = Changes.instruct(actor(:developer), change, "Wait, use blue")
    run_jobs()
    assert %{state: :open} = change = reload(change)
    agent_finishes(change, %{"app.py" => "blue"})
    run_jobs()
    assert %{test: :closed, pull_request: :closed} = Changes.gates(change)
    assert count(:merge_pull) == 0
  end

  test "a pull request behind main cannot be approved until it is rebased and checked again" do
    for {gate, before} <- [test: [], pull_request: [:test]] do
      Fake.reset()
      Repo.delete_all(Pumphouse.Projects.Project)
      change = checked(project())
      for gate <- before, do: {:ok, :approved} = approve(change, gate)
      main_moves(change)
      assert approve(change, gate) == {:ok, :rechecking}
      refute Enum.any?(Changes.approvals(change), &(&1.gate == gate))
      assert {:error, _} = approve(change, gate)

      change = rebase_finishes(change)
      run_jobs()
      assert gate(change, gate) == :closed
      assert {:error, _} = approve(change, gate)
      change = ci_passes(change)
      assert {:error, _} = approve(change, gate)
      change = review_finishes(change)
      assert gate(change, gate) == :waiting
      assert approve(change, gate) == {:ok, :approved}
    end
  end

  test "the last two gates refuse a commit that is no longer the latest, and record the exact one" do
    change = checked(project())

    for gate <- [:test, :pull_request] do
      change = reload(change)
      old = change.head_commit
      new = Fake.push(repo(), Change.branch(change), %{"app.py" => "newer #{gate}"})
      assert {:error, "The branch has moved." <> _} = approve(change, gate)

      assert {:error, "The branch has moved." <> _} =
               Changes.reject(actor(), change, gate, old, "No")

      run_jobs()
      change = change |> reload() |> ci_passes() |> review_finishes()
      if gate == :pull_request, do: {:ok, :approved} = approve(change, :test)
      assert {:error, "The branch has moved." <> _} = approve(change, gate, old)
      assert approve(change, gate, new) == {:ok, :approved}
      assert %{gate: ^gate, commit: ^new} = List.last(Changes.approvals(change))
    end
  end

  test "of two approved changes, the second is rebased and checked again after the first merges" do
    project = project()
    one = checked(project)
    two = project |> second(%{"two.py" => "two"}) |> approve_all()
    one = approve_all(one)
    run_jobs()

    # The one that was approved first merges first.
    assert reload(two).state == :merged
    assert reload(one).state == :open
    run_jobs()
    assert %{stage: :rebase, person_id: nil} = Runs.active(one)
    assert count(:merge_pull) == 1

    one = rebase_finishes(one)
    run_jobs()
    assert %{test: :approved, pull_request: :approved} = Changes.gates(one)
    assert count(:merge_pull) == 1
    one = ci_passes(one)
    run_jobs()
    assert count(:merge_pull) == 1
    one = review_finishes(one)
    run_jobs()
    assert reload(one).state == :merged
    assert %{"app.py" => "mine", "two.py" => "two"} = Fake.files(main())
  end

  test "a change that needs a person does not hold up the others" do
    project = project()
    one = checked(project)
    two = second(project, %{"two.py" => "two"})
    one = approve_all(one)
    two = approve_all(two)
    main_moves(one)
    run_jobs()
    one = rebase_finishes(one)
    run_jobs()
    assert Runs.active(two) == nil
    assert Merge.progress(reload(one)) == :busy

    ci_fails(one)
    review_finishes(one)
    run_jobs()
    assert %{stage: :rebase} = Runs.active(two)
  end

  test "closing a change that waits for its checks lets the next one go ahead" do
    project = project()
    one = checked(project)
    two = second(project, %{"two.py" => "two"})
    one = approve_all(one)
    two = approve_all(two)
    main_moves(one)
    run_jobs()
    assert %{stage: :rebase} = Runs.active(one)
    assert Runs.active(two) == nil
    :ok = Changes.close(actor(), one, "0001")
    run_jobs()
    assert %{stage: :rebase} = Runs.active(two)
  end

  test "a major finding after a clean rebase reopens the pull request gate" do
    change = project() |> checked() |> approve_all()
    # The automatic fix pass is already used up.
    review = Repo.get_by!(Reviews.Review, change_id: change.id)
    finding = %{severity: :major, path: "a", summary: "s", detail: "d", review_id: review.id}
    Repo.insert!(struct!(Reviews.Finding, finding))

    Repo.update_all(where(Runs.Run, change_id: ^change.id, stage: :code),
      set: [fixes_review_id: review.id]
    )

    main_moves(change)
    run_jobs()
    change = change |> rebase_finishes() |> ci_passes()
    assert %{test: :approved, pull_request: :approved} = Changes.gates(change)
    change = review_finishes(change, [:major])
    run_jobs()
    assert %{test: :approved, pull_request: :waiting} = Changes.gates(change)
    assert reload(change).state == :open
    assert count(:merge_pull) == 0

    {:ok, :approved} = approve(change, :pull_request)
    run_jobs()
    assert reload(change).state == :merged
  end

  test "a developer takes a change from its preview to main in the browser" do
    change = change_with_pull(project())
    browser = developer()
    {:ok, page, html} = live(browser, "/projects/shop/changes/0001")
    assert html =~ "still needs CI to pass, a working preview, a completed review"
    refute has_element?(page, "button", "Approve the pull request")

    ci_passes(change)
    # The fix pass is used up, so what this review finds is left for the approver.
    review_finishes(change, [:minor])
    agent_finishes(change, %{"app.py" => "fixed"})
    run_jobs()
    ci_passes(change)
    review_finishes(change, [:minor, :major])

    {:ok, inbox, _html} = live(browser, "/approvals")

    {:error, {:live_redirect, %{to: preview}}} =
      inbox |> element("a", "Try the preview") |> render_click()

    {:ok, view, _html} = live(browser, preview)
    view |> form("#reject", %{"text" => " "}) |> render_submit()
    view |> element("button", "Accept the preview") |> render_click()
    assert_redirect(view, "/projects/shop/changes/0001")

    html = render(page)
    assert html =~ ~r/Major.*A major problem.*app.py:1.*Minor.*A minor problem/s
    {:ok, _inbox, html} = live(browser, "/approvals")
    assert html =~ "Review the pull request"
    {:ok, watching, _html} = live(viewer(), "/projects/shop/changes/0001")
    refute has_element?(watching, "button", "Approve the pull request")

    page |> element("button", "Approve the pull request") |> render_click()
    assert_redirect(page, "/projects/shop/changes/0001")
    assert render(watching) =~ "Waiting to merge"
    run_jobs()
    assert render(watching) =~ ~r/Merged.*on main/s

    # A merged change can still be read, with its reviews.
    [review | _] = reviews = Reviews.list(change)
    assert length(reviews) == 2
    {:ok, list, html} = live(viewer(), "/projects/shop/changes/0001/reviews")
    assert html =~ "1 major, 1 minor"
    assert has_element?(list, "a[href$='/reviews/#{review.id}']")
    {:ok, _view, html} = live(viewer(), "/projects/shop/changes/0001/reviews/#{review.id}")
    assert html =~ "A major problem"
    refute html =~ "no longer counts"
  end

  test "a merge that was cut off is found again on GitHub" do
    change = project() |> checked() |> approve_all()
    commit = change.head_commit
    # GitHub merged it, and the app stopped before it could record that.
    :ok = Fake.report_ready(%{id: repo()}, commit, true)
    {:ok, merged} = Fake.merge_pull(%{id: repo()}, change.pull_number, commit)
    save(change, state: :merging)
    Repo.delete_all(Oban.Job)
    :ok = Changes.sync_all()
    run_jobs()
    assert %{state: :merged, merged_commit: ^merged} = reload(change)
    assert count(:merge_pull) == 1
  end

  test "GitHub's failures are retried, and nobody can touch the change meanwhile" do
    project = project()
    change = project |> checked() |> approve_all()

    for function <- [:merge_commit, :report_ready, :merge_pull] do
      Fake.fail(function)
      assert merge(project) == {:error, "GitHub answered 500"}
      assert %{state: :merging, merge_error: "GitHub answered 500"} = reload(change)
      assert Changes.instruct(actor(), change, "x") == {:error, "The change is being merged."}
      assert Changes.continue(actor(), change) == {:error, "The change is being merged."}
    end

    run_jobs()
    assert %{state: :merged, merge_error: nil} = reload(change)
  end

  test "a merge that GitHub refuses is shown, is no longer ready, and is tried again" do
    project = project()
    change = project |> checked() |> approve_all()
    branch = Change.branch(change)
    Fake.set_pull(repo(), branch, %{number: change.pull_number, state: :closed, merged: nil})
    assert merge(project) == :ok
    assert %{state: :open, merge_error: "Pull Request is not mergeable"} = reload(change)
    assert {:report_ready, [change.head_commit, false]} in Fake.calls()
    {:ok, _view, html} = live(viewer(), "/projects/shop/changes/0001")
    assert html =~ "Pull Request is not mergeable"

    Fake.set_pull(repo(), branch, %{number: change.pull_number, state: :open, merged: nil})
    Changes.enqueue_sync(change)
    run_jobs()
    run_jobs()
    assert %{state: :merged, merge_error: nil} = reload(change)

    refusals = Enum.filter(History.for_project(project.id), &(&1.action =~ "refused"))
    assert length(refusals) == 1
  end
end
