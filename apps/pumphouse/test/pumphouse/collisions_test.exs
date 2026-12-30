defmodule Pumphouse.CollisionsTest do
  use Pumphouse.Case
  alias Pumphouse.{Changes, Projects}
  alias Pumphouse.Changes.{Branch, Collisions}

  defp plan(files),
    do: "# Build\n\n## Files\n\n" <> Enum.map_join(files, "\n", &"- `#{&1}`: why")

  # Takes a change up to a build plan that waits for a person.
  defp planned(project, number, files) do
    change = change(project, "Change #{number}")

    Enum.reduce([:intent, :spec, :build], change, fn stage, change ->
      text = if stage == :build, do: plan(files), else: "# #{stage}"
      change = agent_finishes(change, %{"changes/000#{number}/#{stage}.md" => text})

      if stage != :build,
        do: {:ok, :approved} = Changes.approve(actor(), change, stage, change.head_commit)

      reload(change)
    end)
  end

  defp push_files(project, change, files) do
    branch = "changes/" <> Pumphouse.Changes.Change.label(change)
    commit = Fake.push(project.github_repo_id, branch, files)
    {:ok, _change} = Branch.moved(change, commit)
    reload(change)
  end

  test "plans that list the same file warn both changes before any code is written" do
    project = project()
    one = planned(project, 1, ["app.py", "web/page.html"])
    assert Collisions.of(one) == %{}
    two = planned(project, 2, ["web/page.html", "other.py"])

    assert Collisions.of(one) == %{2 => ["web/page.html"]}
    assert Collisions.of(two) == %{1 => ["web/page.html"]}
    assert gate(two, :build) == :waiting

    for {number, other} <- [{"0001", "0002"}, {"0002", "0001"}], page <- ["", "/build"] do
      {:ok, _view, html} = live(viewer(), "/projects/shop/changes/#{number}#{page}")
      assert html =~ "Other open changes touch the same files"
      assert html =~ "/projects/shop/changes/#{other}"
    end

    {:ok, _view, html} = live(viewer(), "/projects/shop/changes")
    assert html =~ "Overlaps 0002" and html =~ "Overlaps 0001"
  end

  test "a push that touches a file its plan does not list warns pages that are already open" do
    project = project()
    one = planned(project, 1, ["app.py"])
    two = planned(project, 2, ["other.py"])
    {:ok, view, html} = live(viewer(), "/projects/shop/changes/0001")
    refute html =~ "Other open changes"

    two = push_files(project, two, %{"app.py" => "x"})
    assert Collisions.of(one) == %{2 => ["app.py"]}
    assert render(view) =~ "Other open changes"

    # Neither change plans this one, and both touch it.
    push_files(project, one, %{"shared.py" => "1"})
    push_files(project, two, %{"shared.py" => "2"})
    assert Collisions.of(one) == %{2 => ["app.py", "shared.py"]}

    # The warning goes away with its cause.
    push_files(project, two, %{"app.py" => nil, "shared.py" => nil})
    push_files(project, one, %{"shared.py" => nil})
    assert Collisions.of(one) == %{}
    refute render(view) =~ "Other open changes"
  end

  test "other projects and changes that are no longer open do not count" do
    project = project()
    one = planned(project, 1, ["app.py"])
    planned(project("blog"), 1, ["app.py"])
    assert Collisions.of(one) == %{}

    two = planned(project, 2, ["app.py"])
    assert Collisions.of(one) == %{2 => ["app.py"]}

    Repo.update_all(from(c in Pumphouse.Changes.Change, where: c.id == ^two.id),
      set: [state: :closed]
    )

    assert Collisions.of(one) == %{}
    assert Collisions.in_project(Projects.get("shop")) == %{}
  end
end
