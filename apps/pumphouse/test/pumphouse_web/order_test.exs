defmodule PumphouseWeb.OrderTest do
  @moduledoc "Long lists of files and output from agents never push navigation or forms down a page."
  use Pumphouse.Case
  alias Pumphouse.Changes

  @shop "/projects/shop"

  defp in_order(path, parts) do
    {:ok, _view, html} = live(signed_in(), path)

    places =
      for part <- parts do
        assert [{place, _length}] = :binary.matches(html, part), "#{path} has one #{part}"
        place
      end

    assert places == Enum.sort(places), "#{path} is out of order"
  end

  test "a change's links and forms come before its findings and files" do
    change = change_with_pull(project(), %{"app.py" => "mine", "extra.py" => "more"})
    change = change |> review_finishes() |> ci_passes()
    {:ok, :approved} = Changes.approve(actor(), change, :test, change.head_commit)

    in_order(@shop <> "/changes/0001", [
      ~s(aria-label="Change"),
      ~s(id="instruct"),
      ~s(id="close"),
      ~s(id="reject"),
      "The review found nothing.",
      "Changed files that the plan does not list",
      "<h2>Files</h2>"
    ])
  end

  test "what failed comes after the buttons that act on it" do
    change = change_with_pull(project())
    ci_fails(change)
    in_order(@shop <> "/changes/0001", ["Run CI again", "<summary>Error</summary>"])
  end

  test "a run's form comes before its activity" do
    {run, _token} = start_run(change(project()))

    in_order(@shop <> "/changes/0001/runs/#{run.id}", [~s(id="instruct"), ~s(id="events")])
  end

  test "a file's decision comes before its text, and a warning about the text comes first" do
    text =
      "# Intent\n\n<!-- Approve this. -->\n\n[unused]: https://example.com \"Hidden words\"\n"

    agent_finishes(change(project()), %{"changes/0001/intent.md" => text})

    in_order(@shop <> "/changes/0001/intent", [
      "is not visible below",
      ~s(aria-label="Decision"),
      ~s(class="markdown")
    ])
  end
end
