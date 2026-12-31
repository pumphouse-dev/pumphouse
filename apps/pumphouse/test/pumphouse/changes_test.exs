defmodule Pumphouse.ChangesTest do
  use Pumphouse.Case
  alias Pumphouse.{Changes, Projects, Runs}
  alias Pumphouse.Changes.{Change, Plan}

  test "a change goes from intent to a pull request, and code waits for the build plan" do
    project = project()
    change = change(project)
    assert Runs.active(change).stage == :intent
    assert Change.label(change) == "0001"

    change = agent_finishes(change, %{"changes/0001/intent.md" => "# Intent"})
    assert gate(change, :intent) == :waiting
    assert change.intent_text == "# Intent"

    {:ok, :approved} = Changes.approve(actor(), change, :intent, change.head_commit)
    assert Runs.active(change).stage == :spec
    change = agent_finishes(change, %{"changes/0001/spec.md" => "# Spec"})
    {:ok, :approved} = Changes.approve(actor(), change, :spec, change.head_commit)
    assert Runs.active(change).stage == :build

    change =
      agent_finishes(change, %{
        "changes/0001/build.md" =>
          "# Build\n\n## Files\n\n- `app.py`: the app\n- `web/page.html`\n\n## Steps\n- `no.py`"
      })

    planned = for file <- change.files, file.planned, do: file.path
    assert planned == ["app.py", "web/page.html"]
    {:ok, :approved} = Changes.approve(actor(), change, :build, change.head_commit)
    assert Runs.active(change).stage == :code

    change = agent_finishes(change, %{"app.py" => "print()", "extra.py" => "x"})
    run_jobs()
    change = reload(change)
    assert change.pull_state == :open
    assert %{planned: true, changed: true} = Enum.find(change.files, &(&1.path == "app.py"))
    assert %{planned: false, changed: true} = Enum.find(change.files, &(&1.path == "extra.py"))
    assert gate(change, :build) == :approved
    assert gate(change, :test) == :closed
  end

  test "an edit to an approved spec during the code stage reopens the spec and ends the run" do
    change = change_at(project(), :code)
    {run, _token} = start_run(change)
    project = Projects.get("shop")

    commit =
      Fake.push(project.github_repo_id, "changes/0001", %{
        "changes/0001/spec.md" => "# New spec",
        "app.py" => "x"
      })

    :ok =
      Runs.update(run, %Protocol.RunUpdate{state: :running, events: [], costs: [], pushed: commit})

    change = reload(change)
    assert gate(change, :intent) == :approved
    assert gate(change, :spec) == :waiting
    assert gate(change, :build) == :closed
    assert Runs.active(change) == nil

    # The next run may only write stage files again.
    {:ok, :approved} = Changes.approve(actor(), change, :spec, change.head_commit)
    assert Runs.active(change).stage == :build
  end

  test "an approval names the commit on the page, and is refused once the branch moves" do
    project = project()
    change = agent_finishes(change(project), %{"changes/0001/intent.md" => "# One"})
    seen = change.head_commit
    Fake.push(project.github_repo_id, "changes/0001", %{"changes/0001/intent.md" => "# Two"})

    assert {:error, "The branch has moved" <> _} = Changes.approve(actor(), change, :intent, seen)
    run_jobs()
    change = reload(change)
    assert change.intent_text == "# Two"
    assert {:error, "The branch has moved" <> _} = Changes.approve(actor(), change, :intent, seen)
    assert {:ok, :approved} = Changes.approve(actor(), change, :intent, change.head_commit)
    assert [%{commit: commit}] = Changes.approvals(change)
    assert commit == change.head_commit
  end

  test "the first of two decisions counts" do
    change = agent_finishes(change(project()), %{"changes/0001/intent.md" => "# One"})
    assert {:ok, :approved} = Changes.approve(actor(), change, :intent, change.head_commit)
    Runs.finish(Runs.active(change), :stopped, nil)

    assert {:error, "Someone else" <> _} =
             Changes.reject(actor(), change, :intent, change.head_commit, "No")
  end

  test "a rejection needs a comment, which reaches the next run" do
    change = agent_finishes(change(project()), %{"changes/0001/intent.md" => "# One"})

    assert {:error, "Say what" <> _} =
             Changes.reject(actor(), change, :intent, change.head_commit, "  ")

    assert {:ok, :rejected} =
             Changes.reject(actor(), change, :intent, change.head_commit, "Be shorter")

    assert gate(change, :intent) == :closed
    {run, _token} = start_run(change)

    assert {:ok,
            %{
              stage: :intent,
              instructions: [%{author: "owner", text: "Be shorter"}],
              history: history
            }} = Runs.describe(run, true)

    assert history =~ "Add a page"
    assert history =~ "rejected the intent"
  end

  test "a long title is shown in full on the change's page" do
    request = "Add " <> String.duplicate("many ", 22) <> "pages"
    change = change(project(), request <> "\nMore details")
    assert change.title == request
    {:ok, _view, html} = live(viewer(), "/projects/shop/changes/0001")
    [_, heading] = Regex.run(~r/<h1>(.*?)<\/h1>/s, html)
    assert heading =~ request
  end

  test "a change's page shows the whole request when the title leaves some of it out" do
    project = project()
    request = String.duplicate("word ", 150) <> "end\n\n<b>More</b> details"
    change = change(project, request)
    :ok = Changes.instruct(actor(), change, "Something else")
    {:ok, _view, html} = live(viewer(), "/projects/shop/changes/0001")
    [_, shown] = Regex.run(~r/<p class="request detail">(.*?)<\/p>/s, html)
    assert shown == String.replace(request, ["<", ">"], &%{"<" => "&lt;", ">" => "&gt;"}[&1])

    change(project, "Add a page")
    {:ok, _view, html} = live(viewer(), "/projects/shop/changes/0002")
    refute html =~ "request detail"
  end

  test "the intent's heading replaces the title that came from the request" do
    project = project()
    change = change(project, "Make a page that converts temperatures")
    intent = &%{"changes/0001/intent.md" => &1}

    change = agent_finishes(change, intent.("# Intent: Temperature converter\n\n## Problem\n"))
    assert change.title == "Temperature converter"
    {:ok, _view, html} = live(viewer(), "/projects/shop/changes/0001")
    [_, heading] = Regex.run(~r/<h1>(.*?)<\/h1>/s, html)
    assert heading =~ "Temperature converter"
    assert html =~ "Make a page that converts temperatures"

    Fake.push(project.github_repo_id, "changes/0001", intent.("# " <> String.duplicate("é", 121)))
    Changes.enqueue_sync(change)
    run_jobs()
    change = reload(change)
    assert change.title == String.duplicate("é", 119) <> "…"

    # An intent without a name leaves the title alone.
    Fake.push(project.github_repo_id, "changes/0001", intent.("# Intent\n"))
    Changes.enqueue_sync(change)
    run_jobs()
    assert reload(change).intent_text == "# Intent\n"
    assert reload(change).title == change.title
  end

  test "an intent names its change only in the heading that it starts with" do
    assert Plan.title("\n# Temperature converter\r\n\nText") == "Temperature converter"
    assert Plan.title("# Intent - Temperature converter") == "Temperature converter"
    assert Plan.title("# Intent-based routing") == "Intent-based routing"

    for text <- ["", "# ", "# intent", "# Intent:", "Text\n# Late", "## Problem"],
        do: assert(Plan.title(text) == nil)
  end

  test "a title is cut to a length that a runner accepts, whatever its characters" do
    project = project()
    assert change(project, String.duplicate("a", 120)).title == String.duplicate("a", 120)
    change = change(project, String.duplicate("😀", 121))
    assert change.title == String.duplicate("😀", 119) <> "…"
    assert byte_size(change.title) <= 500
  end

  test "viewers cannot do anything" do
    project = project()
    change = change(project)
    viewer = actor(:viewer)
    assert Projects.create(viewer, "other") == {:error, :forbidden}
    assert Projects.create(actor(:developer), "other") == {:error, :forbidden}
    assert Projects.delete(viewer, project, "shop") == {:error, :forbidden}
    assert Projects.delete(actor(:developer), project, "shop") == {:error, :forbidden}
    assert Changes.create(viewer, project, "x") == {:error, :forbidden}
    assert Changes.instruct(viewer, change, "x") == {:error, :forbidden}
    assert Changes.continue(viewer, change) == {:error, :forbidden}
    assert Changes.approve(viewer, change, :intent, "x") == {:error, :forbidden}
    assert Changes.reject(viewer, change, :intent, "x", "x") == {:error, :forbidden}
    assert Runs.stop(viewer, Runs.active(change)) == {:error, :forbidden}
  end

  test "reserved and malformed project names are refused" do
    for name <- ["pumphouse", "app", "www", "new", "a", "Shop", "a--b", "shop-"] do
      assert {:error, reason} = Projects.create(actor(), name)
      assert is_binary(reason)
    end
  end

  test "a page that is out of date cannot continue a run that someone else already continued" do
    change = change(project())
    Runs.finish(Runs.active(change), :interrupted, "Evicted.")
    :ok = Changes.continue(actor(), change)
    change = agent_finishes(change, %{"changes/0001/intent.md" => "# Intent"})
    assert gate(change, :intent) == :waiting

    assert Changes.continue(actor(:developer), change) == {:error, "There is no run to continue."}
    assert gate(change, :intent) == :waiting
  end
end
