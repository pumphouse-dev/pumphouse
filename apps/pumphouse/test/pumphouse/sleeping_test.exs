defmodule Pumphouse.SleepingTest do
  use Pumphouse.Case
  alias Pumphouse.{Changes, Cluster, History, Inbox, Installation, Releases}
  alias Pumphouse.Releases.{Environment, Sleep}

  defp after_hours(hours), do: DateTime.add(DateTime.utc_now(), round(hours * 3600), :second)
  defp desired, do: hd(Cluster.desired().projects)
  defp staging(project), do: Releases.environment(project, :staging)

  test "staging sleeps a day after it was deployed, production never does, and the release does not change" do
    project = live_project()
    before = Releases.newest(project.id)
    Sleep.tick(after_hours(23.9))
    refute staging(project).asleep
    Sleep.tick(after_hours(24.1))
    assert %{asleep: true, state: :healthy} = staging(project)
    assert %{staging: %{asleep: true}, production: %{asleep: false}} = desired()
    assert Releases.newest(project.id) == before
    assert [%{unhealthy_sites: []}] = Installation.describe().projects

    # What the controller says about a site without pods is not a failure.
    site_is(project, :staging, :asleep)
    site_is(project, :staging, :pending)
    assert %{asleep: true, state: :healthy} = staging(project)
  end

  test "waking starts another day, and only a developer can do it" do
    project = live_project()
    Sleep.tick(after_hours(25))
    assert Sleep.wake(actor(:viewer), staging(project)) == {:error, :forbidden}
    assert staging(project).asleep

    # The site was deployed long ago.
    Repo.update_all(Environment, set: [woken_at: after_hours(-100)])
    :ok = Sleep.wake(actor(:developer), staging(project))
    assert %{asleep: false, state: :pending} = staging(project)
    assert {:error, "The site is already awake."} = Sleep.wake(actor(), staging(project))
    site_is(project, :staging, :healthy)
    Sleep.tick(after_hours(23.9))
    refute staging(project).asleep
    Sleep.tick(after_hours(24.1))
    assert staging(project).asleep

    assert %{person: %{username: "dev"}} =
             Enum.find(History.for_project(project.id), &(&1.action == "Woke staging"))
  end

  test "a new deployment wakes staging" do
    project = live_project()
    Sleep.tick(after_hours(25))
    merge_change(project, %{"a.py" => "1"})
    assert staging(project).asleep
    reaches_staging(project)
    assert %{asleep: false, state: :healthy} = staging(project)
  end

  test "constant visits neither delay sleep nor wake a site" do
    project = live_project()
    change = project |> change_with_pull() |> ci_passes()
    before = Repo.all(from e in Environment, order_by: e.id)

    for browser <- [viewer(), developer()],
        path <- ["/environments/staging", "/changes/0001/preview", ""],
        do: browser |> get("/projects/shop" <> path) |> html_response(200)

    assert Repo.all(from e in Environment, order_by: e.id) == before
    Sleep.tick(after_hours(24.1))
    assert reload(change).preview.asleep
    viewer() |> get("/projects/shop/changes/0001/preview") |> html_response(200)
    assert reload(change).preview.asleep
  end

  test "a preview that sleeps still counts as checked, and wakes without losing its place" do
    project = live_project()
    change = project |> change_with_pull() |> ci_passes() |> review_finishes()
    assert [%{gate: :test}] = Inbox.list()
    Sleep.tick(after_hours(24.1))
    assert %{asleep: true, state: :healthy} = reload(change).preview
    assert [%{previews: [%{asleep: true}]}] = Cluster.desired().projects
    assert [%{gate: :test}] = Inbox.list()

    assert Sleep.wake(actor(:viewer), reload(change).preview) == {:error, :forbidden}
    :ok = Sleep.wake(actor(:developer), reload(change).preview)
    assert %{asleep: false, state: :pending} = reload(change).preview
    change |> ci_passes() |> approve_all()
    run_jobs()
    assert reload(change).state == :merged
    assert %{state: :removing, asleep: false} = reload(change).preview
    assert Changes.gates(change).test == :approved
  end

  test "a new commit wakes a preview" do
    project = live_project()
    change = project |> change_with_pull() |> ci_passes()
    Sleep.tick(after_hours(24.1))
    assert reload(change).preview.asleep
    Fake.push(project.github_repo_id, "changes/0001", %{"app.py" => "newer"})
    Changes.enqueue_sync(change)
    run_jobs()
    assert %{preview: %{asleep: false, state: :healthy}} = ci_passes(change)
  end
end
