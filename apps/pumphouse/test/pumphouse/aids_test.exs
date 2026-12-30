defmodule Pumphouse.AidsTest do
  use Pumphouse.Case
  alias Pumphouse.Changes
  alias Pumphouse.Changes.Aids
  alias Pumphouse.{Projects, Runs}

  defp unplanned(change), do: Enum.map(Aids.unplanned(reload(change)), & &1.path)
  defp repo, do: Projects.get("shop").github_repo_id

  test "dependency files of both languages are highlighted in any folder" do
    for name <-
          ~w(pyproject.toml requirements.txt uv.lock poetry.lock pip.conf uv.toml package.json
             package-lock.json yarn.lock pnpm-lock.yaml .npmrc .yarnrc.yml),
        folder <- ["", "web/", "a/b c/"] do
      assert Aids.highlight(folder <> name) == :dependency, folder <> name
    end
  end

  test "the files that decide how a project is built and worked on are highlighted" do
    for path <-
          ~w(.github/workflows/ci.yml .github/CODEOWNERS Dockerfile pumphouse.yaml AGENTS.md
             web/Dockerfile docs/AGENTS.md) do
      assert Aids.highlight(path) == :configuration, path
    end

    for path <- ~w(app.py package.json.md my-package.json src/github/a.py package.json/readme) do
      assert Aids.highlight(path) == nil, path
    end
  end

  test "every changed file that build.md does not list is found, and only those" do
    change =
      change_with_pull(project(), %{
        "app.py" => "mine",
        "web/extra.ts" => "x",
        "changes/0002/intent.md" => "someone else's",
        "changes/0001/notes.md" => "more"
      })

    assert unplanned(change) == [
             "changes/0001/notes.md",
             "changes/0002/intent.md",
             "web/extra.ts"
           ]

    # A plan that lists it settles the matter.
    build = change.build_text <> "- `web/extra.ts`\n"
    Fake.push(repo(), "changes/0001", %{"changes/0001/build.md" => build})
    Changes.enqueue_sync(change)
    run_jobs()
    assert unplanned(change) == ["changes/0001/notes.md", "changes/0002/intent.md"]
  end

  test "both names of a renamed file count" do
    change =
      change_with_pull(project(), %{"app.py" => nil, "moved.py" => "mine", "Dockerfile" => nil})

    assert unplanned(change) == ["Dockerfile", "moved.py"]
  end

  test "the approver sees both lists, and the reviewing agent is told of neither" do
    change =
      project()
      |> change_with_pull(%{"app.py" => "mine", "web/package.json" => "{}", "<b>x" => "y"})
      |> ci_passes()

    {run, _token} = start_run(change)
    {:ok, described} = Runs.describe(run, true)
    told = inspect(described, limit: :infinity, printable_limit: :infinity)
    refute told =~ "package.json"
    refute told =~ "plan"

    {:ok, _view, html} = live(viewer(), "/projects/shop/changes/0001")
    [_, unplanned] = String.split(html, "Changed files that the plan does not list")
    [unplanned, highlighted] = String.split(unplanned, "Files that decide what is installed")
    assert unplanned =~ "web/package.json"
    assert unplanned =~ "&lt;b&gt;x"
    refute unplanned =~ "app.py"
    assert highlighted =~ ~r/web\/package.json.*Dependencies/s
  end

  test "a change that is too large to list says so" do
    Fake.too_many_files()
    change_with_pull(project())
    {:ok, _view, html} = live(viewer(), "/projects/shop/changes/0001")
    assert html =~ "too large for GitHub to list"
  end
end
