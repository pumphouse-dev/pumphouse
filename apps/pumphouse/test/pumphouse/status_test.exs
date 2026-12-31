defmodule Pumphouse.StatusTest do
  use Pumphouse.Case
  alias Pumphouse.{Changes, Runs}

  # The words of the badges beside a change, on both pages that list changes.
  defp badges(change) do
    [on_project, on_changes] =
      for path <- ["/projects/shop", "/projects/shop/changes"] do
        {:ok, _view, html} = live(viewer(), path)
        label = Changes.Change.label(change)
        [_before, row] = String.split(html, ~s(<code>#{label}</code>))
        [row | _rest] = String.split(row, "</li>")

        for [_all, inner] <- Regex.scan(~r/<span class="badge[^>]*>(.*?)<\/span>/s, row),
            do:
              inner |> String.replace(~r/<svg.*<\/svg>/s, "") |> String.split() |> Enum.join(" ")
      end

    assert on_project == on_changes
    on_project
  end

  test "an open change says what it is doing while its files are written" do
    project = project()
    change = change(project)
    assert badges(change) == ["Intent queued"]

    Runs.start_queued()
    assert badges(change) == ["Intent starting"]

    change = agent_finishes(change, %{"changes/0001/intent.md" => "# Intent"})
    assert badges(change) == ["Intent needs a decision"]

    {:ok, :approved} = Changes.approve(actor(), change, :intent, change.head_commit)
    assert badges(change) == ["Spec queued"]
  end

  test "a run that did not finish shows how it ended, with the gate that still waits" do
    project = project()
    [one, two, three] = for n <- 1..3, do: change(project, "Change #{n}")
    Runs.finish(Runs.active(one), :failed, "The agent stopped.")
    Runs.finish(Runs.active(two), :over_budget, Runs.over_budget())
    assert badges(one) == ["Intent failed"]
    assert badges(two) == ["Intent limit reached"]

    three = agent_finishes(three, %{"changes/0003/intent.md" => "# Intent"})
    :ok = Changes.instruct(actor(), three, "Shorter")
    assert badges(three) == ["Intent queued"]
    Runs.stop(actor(), Runs.active(three))
    assert badges(three) == ["Intent stopped", "Intent needs a decision"]
  end

  test "a run that finished without its file still has a label" do
    change = change(project())
    {run, _token} = start_run(change)
    {:ok, _described} = Runs.describe(run, true)
    assert badges(change) == ["Intent running"]
    :ok = run_ends(run)
    assert badges(change) == ["Intent finished"]
  end

  test "a change with code shows its review, its failed CI, and the checks that it waits for" do
    change = change_with_pull(project())
    assert "Review queued" in badges(change)

    change = review_finishes(change)
    assert "Waiting for checks" in badges(change)

    change = ci_fails(change)
    assert "CI failed" in badges(change)
    refute "Waiting for checks" in badges(change)

    change = ci_passes(change)
    assert badges(change) == ["Test needs a decision", "Preview live"]

    :ok = Changes.pull_changed(change, change.pull_number, :closed)
    assert "Pull request closed" in badges(change)
  end

  test "an open page follows a run as it starts" do
    change = change(project())
    Runs.start_queued()
    {:ok, view, _html} = live(viewer(), "/projects/shop/changes")
    {run, _token} = start_run(change)
    {:ok, _described} = Runs.describe(run, true)
    assert render(view) =~ ~r/Intent\s+running/
  end
end
