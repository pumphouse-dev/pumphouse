defmodule Pumphouse.ChangesTest do
  use Pumphouse.Case
  alias Pumphouse.{Changes, Projects, Runs}
  alias Pumphouse.Changes.Change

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
end

defmodule Pumphouse.NumberingTest do
  @moduledoc "Uses real connections, because the usual test sandbox shares one."
  use ExUnit.Case
  import Ecto.Query
  alias Pumphouse.Accounts.{Actor, Person}
  alias Pumphouse.Changes.Change
  alias Pumphouse.{Changes, Repo}
  alias Pumphouse.Projects.{Limits, Project}

  test "people who create changes at the same time never share a number" do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
      person = Repo.insert!(%Person{github_id: 99, username: "p"})

      project =
        Repo.insert!(%Project{
          name: "busy",
          state: :active,
          nonce: "n",
          github_repo_id: 99,
          limits: %Limits{}
        })

      actor = %Actor{role: :developer, session: nil, person: person}

      try do
        numbers =
          1..20
          |> Task.async_stream(
            fn n ->
              Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
                {:ok, change} = Changes.create(actor, project, "Change #{n}")
                change.number
              end)
            end,
            max_concurrency: 5,
            timeout: 30_000
          )
          |> Enum.map(fn {:ok, number} -> number end)

        assert Enum.sort(numbers) == Enum.to_list(1..20)
        assert Repo.aggregate(from(c in Change, where: c.project_id == ^project.id), :count) == 20
      after
        Repo.delete!(project)
        Repo.delete!(person)
      end
    end)
  end
end
