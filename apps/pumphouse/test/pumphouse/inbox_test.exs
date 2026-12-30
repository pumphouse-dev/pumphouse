defmodule Pumphouse.InboxTest do
  use Pumphouse.Case
  alias Pumphouse.{Changes, History, Inbox, Projects, Runs}

  defp waiting,
    do:
      for(
        item <- Inbox.list(),
        do: {item.change.project.name, item.change.number, item.gate, item.run && item.run.state}
      )

  test "the inbox lists every waiting gate and every run that needs a person, oldest first" do
    shop = project()
    blog = project("blog")
    [one, two, three, four] = for n <- 1..4, do: change(shop, "Change #{n}")
    other = change(blog)
    assert waiting() == []

    Runs.finish(Runs.active(two), :interrupted, "Evicted.")
    agent_finishes(other, %{"changes/0001/intent.md" => "# Intent"})
    Runs.finish(Runs.active(three), :over_budget, Runs.over_budget())
    # Whoever stopped this one knows about it.
    Runs.stop(actor(), Runs.active(four))

    assert waiting() == [
             {"shop", 2, nil, :interrupted},
             {"blog", 1, :intent, nil},
             {"shop", 3, nil, :over_budget}
           ]

    # Acting on a change takes it out.
    :ok = Changes.continue(actor(), two)
    other = reload(other)
    {:ok, :approved} = Changes.approve(actor(), other, :intent, other.head_commit)
    assert waiting() == [{"shop", 3, nil, :over_budget}]
    assert Runs.active(one)

    :ok = Projects.delete(actor(), shop, "shop")
    assert waiting() == []
  end

  test "every gate that a developer decides on appears in turn" do
    change = change(project())

    for stage <- [:intent, :spec, :build] do
      change = agent_finishes(reload(change), %{"changes/0001/#{stage}.md" => "# #{stage}"})
      assert waiting() == [{"shop", 1, stage, nil}]
      {:ok, :approved} = Changes.approve(actor(), change, stage, change.head_commit)
      assert waiting() == []
    end
  end

  test "a run that failed after its file was written offers both ways on" do
    project = project()
    change = agent_finishes(change(project), %{"changes/0001/intent.md" => "# Intent"})
    :ok = Changes.instruct(actor(), change, "Shorter")
    assert waiting() == []
    Runs.finish(Runs.active(change), :failed, "The agent stopped.")
    assert waiting() == [{"shop", 1, :intent, :failed}]
  end

  test "a comment is recorded and changes no gate, starts no run, and never reaches the agent" do
    change = agent_finishes(change(project()), %{"changes/0001/intent.md" => "# Intent"})
    before = Changes.gates(change)

    assert Changes.comment(actor(:viewer), change, "Hello") == {:error, :forbidden}
    assert Changes.comment(actor(:developer), change, " ") == {:error, "Write a comment first."}
    :ok = Changes.comment(actor(:developer), change, "I would accept this")

    assert Changes.gates(change) == before
    assert Runs.active(change) == nil
    assert [%{text: "I would accept this", person: %{username: "dev"}}] = Changes.comments(change)

    assert [%{action: "Commented", detail: "I would accept this", person: %{username: "dev"}} | _] =
             History.for_project(change.project_id)

    :ok = Changes.instruct(actor(), change, "Go on")
    {run, _token} = start_run(change)
    {:ok, described} = Runs.describe(run, true)
    refute inspect(described, limit: :infinity, printable_limit: :infinity) =~ "I would accept"
  end

  test "the history records the commit of each decision" do
    change = agent_finishes(change(project()), %{"changes/0001/intent.md" => "# Intent"})
    commit = change.head_commit
    {:ok, :rejected} = Changes.reject(actor(:developer), change, :intent, commit, "Shorter")

    assert %{commit: ^commit, detail: "Shorter", person: %{username: "dev"}} =
             Enum.find(History.for_project(change.project_id), &(&1.action =~ "Rejected"))
  end
end
