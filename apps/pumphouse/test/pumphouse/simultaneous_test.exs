defmodule Pumphouse.SimultaneousTest do
  @moduledoc "People who act at the same moment. This uses real connections, because the usual test sandbox shares one."
  use ExUnit.Case
  import Ecto.Query
  import Pumphouse.Case
  alias Ecto.Adapters.SQL.Sandbox
  alias Pumphouse.Accounts.Person
  alias Pumphouse.{Changes, GitHub, History, Releases, Repo, Runs}
  alias Pumphouse.Projects.Project
  alias Pumphouse.Runs.Run

  setup do
    GitHub.Fake.reset()

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        for table <- [Project, Person, Oban.Job], do: Repo.delete_all(table)
      end)
    end)
  end

  defp unboxed(action), do: Sandbox.unboxed_run(Repo, action)

  defp together(actions) do
    actions
    |> Task.async_stream(&unboxed/1, max_concurrency: 5, timeout: 30_000)
    |> Enum.map(fn {:ok, result} -> result end)
  end

  defp history(change, action),
    do:
      Repo.aggregate(
        from(h in History, where: h.change_id == ^change.id and h.action == ^action),
        :count
      )

  test "people who create changes never share a number" do
    project = unboxed(fn -> project() end)
    dev = unboxed(fn -> actor(:developer) end)

    numbers =
      together(
        for n <- 1..20 do
          fn ->
            {:ok, change} = Changes.create(dev, project, "Change #{n}")
            change.number
          end
        end
      )

    assert Enum.sort(numbers) == Enum.to_list(1..20)
  end

  test "people who start a run get one run, and every instruction reaches it" do
    {change, people} =
      unboxed(fn ->
        change = change(project())
        Runs.stop(actor(), Runs.active(change))
        {change, [actor(), actor(:developer)]}
      end)

    results =
      together(
        for n <- 1..10 do
          fn -> Changes.instruct(Enum.at(people, rem(n, 2)), change, "Instruction #{n}") end
        end
      )

    assert Enum.uniq(results) == [:ok]

    unboxed(fn ->
      assert [run] =
               Repo.all(from r in Run, where: r.change_id == ^change.id and r.state == :queued)

      # The change's own request was not delivered before the run stopped, so it comes first.
      assert [%{text: "Add a page"} | rest] = Runs.instructions(run)
      assert length(rest) == 10
    end)
  end

  test "of the people who continue a run, one does" do
    {change, people} =
      unboxed(fn ->
        change = change(project())
        Runs.finish(Runs.active(change), :interrupted, "Evicted.")
        {change, [actor(), actor(:developer)]}
      end)

    results =
      together(for n <- 1..6, do: fn -> Changes.continue(Enum.at(people, rem(n, 2)), change) end)

    assert Enum.count(results, &(&1 == :ok)) == 1
    assert Enum.count(results, &(&1 == {:error, "A run is already active."})) == 5
    unboxed(fn -> assert history(change, "Continued the run") == 1 end)
  end

  test "of the people who approve and reject a gate, the first counts" do
    {change, people} =
      unboxed(fn ->
        change = agent_finishes(change(project()), %{"changes/0001/intent.md" => "# Intent"})
        {change, [actor(), actor(:developer)]}
      end)

    results =
      together(
        for n <- 1..6 do
          person = Enum.at(people, rem(n, 2))

          if rem(n, 3) == 0,
            do: fn -> Changes.reject(person, change, :intent, change.head_commit, "No") end,
            else: fn -> Changes.approve(person, change, :intent, change.head_commit) end
        end
      )

    assert [{:ok, _decision}] = Enum.filter(results, &match?({:ok, _}, &1))
    assert Enum.count(results, &match?({:error, _}, &1)) == 5

    unboxed(fn ->
      assert [_one] = Changes.approvals(change)

      assert [_one] =
               Repo.all(from r in Run, where: r.change_id == ^change.id and r.state == :queued)
    end)
  end

  test "a change merges once, however many jobs try" do
    {project, change} =
      unboxed(fn ->
        project = project()

        change =
          project |> change_with_pull() |> ci_passes() |> review_finishes() |> approve_all()

        {project, change}
      end)

    job = %Oban.Job{args: %{"project_id" => project.id}}
    together(for _ <- 1..4, do: fn -> Changes.Merge.perform(job) end)

    unboxed(fn ->
      assert reload(change).state == :merged
      assert history(change, "Merged the change") == 1
      assert history(change, "GitHub refused the merge") == 0
    end)
  end

  test "of the people who approve a release, or go back from it, the first counts" do
    {project, release, people} =
      unboxed(fn ->
        project = live_project()
        merge_change(project, %{"a.py" => "1"})
        {project, reaches_staging(project), [actor(), actor(:developer)]}
      end)

    first_counts = fn act ->
      results = together(for n <- 1..6, do: fn -> act.(Enum.at(people, rem(n, 2))) end)
      assert Enum.count(results, &(&1 == :ok)) == 1
      assert Enum.count(results, &match?({:error, _}, &1)) == 5
    end

    first_counts.(&Releases.approve(&1, release, "0001"))

    unboxed(fn ->
      assert [%{cause: :approval}, _first] = Releases.deployments(project, :production)
      site_is(project, :production, :healthy)
    end)

    first_counts.(&Releases.rollback(&1, project, 1))

    unboxed(fn ->
      assert [%{cause: :rollback}, _, _] = Releases.deployments(project, :production)
    end)
  end

  test "of the people who stop a run, one is recorded" do
    {change, run, people} =
      unboxed(fn ->
        change = change(project())
        {change, Runs.active(change), [actor(), actor(:developer)]}
      end)

    together(for n <- 1..4, do: fn -> Runs.stop(Enum.at(people, rem(n, 2)), run) end)
    unboxed(fn -> assert history(change, "Stopped the run") == 1 end)
  end
end
