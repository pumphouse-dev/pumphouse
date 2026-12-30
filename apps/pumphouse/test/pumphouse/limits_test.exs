defmodule Pumphouse.LimitsTest do
  use Pumphouse.Case
  alias Pumphouse.{Changes, Cluster, History, Inbox, Projects, Runs}
  alias Pumphouse.Projects.Limits
  alias Pumphouse.Runs.ModelCost

  # At the test's prices, a million output tokens cost $7.50.
  defp spend(run, sequence, tokens) do
    cost = %Protocol.Cost{
      sequence: sequence,
      input_tokens: 0,
      cached_tokens: 0,
      output_tokens: tokens
    }

    Runs.update(run, %Protocol.RunUpdate{state: :running, events: [], costs: [cost]})
  end

  defp set(project, fields) do
    limits =
      project
      |> Projects.limits()
      |> Map.take([:monthly_microdollars, :active_runs, :site_size, :replicas])

    Projects.set_limits(actor(), project, Map.merge(limits, Map.new(fields)))
  end

  defp budget?(run) do
    {:ok, described} = Runs.describe(run, false)
    described.budget_left
  end

  defp over_budget(run),
    do: Runs.update(run, %Protocol.RunUpdate{state: :over_budget, events: [], costs: []})

  defp started(changes) do
    Runs.start_queued()
    for change <- changes, do: elem(start_run(change), 0)
  end

  test "runs that reach the limit together overshoot by no more than the calls in progress" do
    project = project()
    changes = for n <- 1..3, do: change(project, "Change #{n}")
    runs = started(changes)
    [first | _] = runs
    # $19.50 of $20 is spent, and every run is allowed one more call.
    :ok = spend(first, 1, 2_600_000)
    assert Enum.all?(runs, &budget?/1)

    # Each call costs $0.75. None of the runs may make another.
    for run <- runs, do: :ok = spend(run, 2, 100_000)
    assert Projects.spent_this_month(project) == 19_500_000 + 3 * 750_000
    refute Enum.any?(runs, &budget?/1)

    for run <- runs, do: :ok = over_budget(run)
    assert Enum.map(Inbox.list(), & &1.run.state) == [:over_budget, :over_budget, :over_budget]
    assert Cluster.desired().runs == []

    # Another project has its own limit.
    [other] = started([change(project("blog"))])
    assert budget?(other)
  end

  for way <- [:raise, :new_month] do
    test "a developer can continue a run that the limit ended after a #{way}" do
      project = project()
      change = change(project)
      [run] = started([change])
      :ok = spend(run, 1, 3_000_000)
      :ok = over_budget(run)

      # Until then, a new run ends before it starts.
      :ok = Changes.continue(actor(:developer), change)
      Runs.start_queued()
      assert Runs.active(change) == nil
      assert Runs.latest(change).state == :over_budget

      case unquote(way) do
        :raise ->
          :ok = set(project, monthly_microdollars: 50_000_000)

        :new_month ->
          last_month = Date.add(Date.beginning_of_month(Date.utc_today()), -1)

          Repo.update_all(ModelCost,
            set: [inserted_at: DateTime.new!(last_month, ~T[23:59:59.999999])]
          )
      end

      # Nothing starts by itself.
      Runs.start_queued()
      assert Runs.active(change) == nil

      :ok = Changes.continue(actor(:developer), change)
      [next] = started([change])
      assert budget?(next)
    end
  end

  test "a new limit applies to the next model call of a run that is already going" do
    project = project()
    [run] = started([change(project)])
    :ok = spend(run, 1, 1_000_000)
    assert budget?(run)
    :ok = set(project, monthly_microdollars: 5_000_000)
    refute budget?(run)
  end

  test "a queued run starts when another ends, and never before" do
    project = project()
    :ok = set(project, active_runs: 1)
    [one, two, three] = changes = for n <- 1..3, do: change(project, "Change #{n}")
    states = fn -> for change <- changes, do: Runs.latest(change).state end

    Runs.start_queued()
    Runs.start_queued()
    assert states.() == [:starting, :queued, :queued]
    assert Runs.active(two).waiting_for == "The project already has 1 active run."

    Runs.finish(Runs.active(one), :stopped, nil)
    Runs.start_queued()
    assert states.() == [:stopped, :starting, :queued]

    # A higher limit lets the next one in at once.
    :ok = set(project, active_runs: 2)
    Runs.start_queued()
    assert states.() == [:stopped, :starting, :starting]

    # A lower one leaves the runs that are active alone.
    :ok = set(project, active_runs: 1)
    Runs.start_queued()
    assert states.() == [:stopped, :starting, :starting]
    assert Runs.active(three).waiting_for =~ "The cluster"
  end

  test "only the owner changes limits, and the history says what changed" do
    project = project()
    limits = %{monthly_microdollars: 1_000_000, active_runs: 1, site_size: :large, replicas: 2}

    for role <- [:developer, :viewer],
        do: assert(Projects.set_limits(actor(role), project, limits) == {:error, :forbidden})

    assert [%{size: :small, replicas: 1}] = Cluster.desired().projects
    :ok = Projects.set_limits(actor(), project, limits)
    assert [%{size: :large, replicas: 2}] = Cluster.desired().projects

    assert [%{action: "Changed the limits", detail: detail, person: %{username: "owner"}} | _] =
             History.for_project(project.id)

    assert detail =~ "Monthly spending from $20.00 to $1.00"
    assert detail =~ "Active runs from 3 to 1"
    assert detail =~ "Site size from small to large"
    assert detail =~ "Production copies from 1 to 2"

    # Saving the same limits again records nothing.
    count = length(History.for_project(project.id))
    :ok = Projects.set_limits(actor(), project, limits)
    assert length(History.for_project(project.id)) == count
  end

  test "limits are read exactly, and anything else is refused" do
    parse =
      &Limits.parse(
        Map.merge(
          %{
            "dollars" => "20",
            "active_runs" => "3",
            "site_size" => "small",
            "replicas" => "1"
          },
          &1
        )
      )

    for {text, microdollars} <- [
          {"0", 0},
          {"20", 20_000_000},
          {" 0.29 ", 290_000},
          {"4.5", 4_500_000},
          {"9999.99", 9_999_990_000}
        ] do
      assert {:ok, %{monthly_microdollars: ^microdollars}} = parse.(%{"dollars" => text})
    end

    for bad <- ["", "-1", "1e3", "10000", "1.234", "$5", "5\n6", "NaN"],
        do: assert({:error, "Write the spending" <> _} = parse.(%{"dollars" => bad}))

    for bad <- ["", "0", "11", "2.5", "two"],
        do: assert({:error, "A project can" <> _} = parse.(%{"active_runs" => bad}))

    for bad <- ["", "0", "6", "1.5"],
        do: assert({:error, "Production can" <> _} = parse.(%{"replicas" => bad}))

    assert {:error, "Choose" <> _} = parse.(%{"site_size" => "huge"})
  end
end
