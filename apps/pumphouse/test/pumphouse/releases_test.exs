defmodule Pumphouse.ReleasesTest do
  use Pumphouse.Case
  alias Pumphouse.{Changes, CI, Cluster, Config, History, Inbox, Installation, Projects, Releases}
  alias Pumphouse.Changes.Merge
  alias Pumphouse.CI.Result
  alias Pumphouse.Releases.{Deployment, Environment, Release}

  defp states(project), do: for(r <- Releases.list(project), do: {r.number, r.state})
  defp list(release), do: release |> Releases.change_list() |> Releases.label()
  defp desired(name \\ "shop"), do: Enum.find(Cluster.desired().projects, &(&1.name == name))
  defp newest(project), do: Releases.newest(project.id)
  defp approve(release, role \\ :owner), do: Releases.approve(actor(role), release, list(release))
  defp actions(project), do: for(h <- History.for_project(project.id), do: h.action)
  defp repo(project), do: project.github_repo_id

  # The change's approved commit, right before GitHub is asked to merge it.
  defp ready_to_merge(project) do
    change = project |> change_with_pull() |> ci_passes() |> review_finishes()
    approve_all(change)
  end

  defp merge(project), do: Merge.perform(%Oban.Job{args: %{"project_id" => project.id}})

  test "the starter project goes through staging to production without an approval" do
    project = project()
    assert [{1, :building}] = states(project)
    release = newest(project)
    assert release.commit == Fake.repo(repo(project)).branches["main"]
    assert release.health_path == "/"
    assert %{staging: nil, production: nil} = desired()

    main_ends(project, release.commit)
    digest = digest(release.commit)
    assert %{staging: %{digest: ^digest, asleep: false}, production: nil} = desired()
    site_is(project, :staging, :pending)
    assert [{1, :building}] = states(project)
    site_is(project, :staging, :healthy)
    assert [{1, :waiting}] = states(project)
    assert %{production: %{digest: ^digest}} = desired()
    # It is on its way, so nobody is asked about it.
    assert Inbox.releases() == []
    site_is(project, :production, :healthy)
    assert [{1, :live}] = states(project)

    assert [%{cause: :automatic, person: nil, state: :healthy}] =
             Releases.deployments(project, :production)

    assert ["Release 1 went live", "Release 1 is healthy in staging", "Created release 1" | _] =
             actions(project)
  end

  test "the first release of a project from before there were releases waits for an approval" do
    project = project()
    Repo.delete_all(Release)
    Repo.update_all(Projects.Project, set: [next_release: 1])
    merge_change(project, %{"a.py" => "1"})
    release = reaches_staging(project)
    assert %{number: 1, state: :waiting} = release
    assert %{production: nil} = desired()
    assert [%{id: id}] = Inbox.releases()
    assert id == release.id
    assert list(release) == "0001"
    assert %{state: :live} = goes_live(project)
    assert {:error, _nothing} = Releases.rollback_target(project)
  end

  test "a merge creates a release, staging runs it, and production gets the same image only after an approval" do
    project = live_project()
    change = merge_change(project, %{"a.py" => "1"})
    release = newest(project)
    assert %{number: 2, state: :building} = release
    assert release.commit == change.merged_commit
    before = desired().production

    release = reaches_staging(project)
    assert release.state == :waiting
    assert desired().production == before
    assert desired().staging.digest == release.digest
    assert [%{number: 2}] = Inbox.releases()

    assert Releases.approve(actor(:viewer), release, list(release)) == {:error, :forbidden}
    assert desired().production == before
    :ok = approve(release, :developer)
    assert desired().production.digest == desired().staging.digest
    assert Inbox.releases() == []
    site_is(project, :production, :healthy)
    assert [{2, :live}, {1, :retired}] = states(project)

    assert %{person: %{username: "dev"}, detail: "Changes: 0001"} =
             Enum.find(History.for_project(project.id), &(&1.action =~ "Approved release 2"))
  end

  test "a second merge retires the release that waits, and the new one lists both changes" do
    project = live_project()
    merge_change(project, %{"a.py" => "1"})
    first = reaches_staging(project)
    assert list(first) == "0001"
    merge_change(project, %{"b.py" => "1"})
    assert [{3, :building}, {2, :retired}, {1, :live}] = states(project)
    assert {:error, "Only the newest" <> _} = approve(first)

    second = reaches_staging(project)
    assert list(second) == "0001, 0002"
    assert Releases.label(Releases.own_changes(second)) == "0002"
    # A page that was drawn before the second merge shows a shorter list.
    assert {:error, "The list of changes" <> _} = Releases.approve(actor(), second, "0001")
    :ok = approve(second)
  end

  test "a release that is still building when a newer one is created fails, and its staging deployment ends" do
    project = live_project()
    merge_change(project, %{"a.py" => "1"})
    main_ends(project, newest(project).commit)
    live = newest(project)
    old = Releases.environment(project, :staging).deployment_id
    merge_change(project, %{"b.py" => "1"})
    assert [{3, :building}, {2, :failed}, {1, :live}] = states(project)
    assert %{failure: :superseded} = Repo.reload!(live)
    assert Repo.get!(Deployment, old).state == :failed
    assert {:error, "Only the newest" <> _} = Releases.retry(actor(), live)

    # A late report about the old deployment changes nothing.
    report(sites: [%{project: "shop", environment: "staging", deployment: old, state: "healthy"}])

    assert [{3, :building}, {2, :failed}, {1, :live}] = states(project)
  end

  test "a merge in the middle of a production deployment retires the release, which still goes live" do
    project = live_project()
    merge_change(project, %{"a.py" => "1"})
    release = reaches_staging(project)
    :ok = approve(release)
    merge_change(project, %{"b.py" => "1"})
    assert [{3, :building}, {2, :retired}, {1, :live}] = states(project)

    waiting = reaches_staging(project)
    assert waiting.state == :waiting
    assert list(waiting) == "0001, 0002"
    assert {:error, "Release 2 is being deployed" <> _} = approve(waiting)
    assert {:error, "Release 2 is being deployed" <> _} = Releases.rollback(actor(), project, 1)
    assert Inbox.releases() == []

    site_is(project, :production, :healthy)
    assert [{3, :waiting}, {2, :live}, {1, :retired}] = states(project)
    assert list(waiting) == "0002"
    :ok = approve(waiting)
  end

  test "a failed production deployment leaves the live release running, and can be approved again" do
    project = live_project()
    merge_change(project, %{"a.py" => "1"})
    before = desired().production
    release = reaches_staging(project)
    :ok = approve(release)
    site_is(project, :production, :failed, "exit 1")
    assert [{2, :waiting}, {1, :live}] = states(project)
    assert desired().production == before
    assert [%{state: :failed, error: "exit 1"}, _] = Releases.deployments(project, :production)
    # The old pods never stopped, and the controller says so again.
    site_is(project, :production, :healthy)
    assert [{2, :waiting}, {1, :live}] = states(project)
    :ok = approve(release)
    site_is(project, :production, :healthy)
    assert [{2, :live}, {1, :retired}] = states(project)
  end

  test "a failed first production deployment leaves nothing in production until someone approves it" do
    project = project()
    reaches_staging(project)
    site_is(project, :production, :failed, "exit 1")
    assert [{1, :waiting}] = states(project)
    assert desired().production == nil
    assert [%{unhealthy_sites: []}] = Installation.describe().projects
    assert [%{number: 1}] = Inbox.releases()
    :ok = approve(newest(project))
    site_is(project, :production, :healthy)
    assert [{1, :live}] = states(project)
  end

  describe "rolling back" do
    test "goes to the release that was live before, and a second rollback undoes the first" do
      project = live_project()
      assert {:error, "No other release has been live" <> _} = Releases.rollback_target(project)
      assert {:error, _} = Releases.rollback(actor(), project, 1)
      merge_change(project, %{"a.py" => "1"})
      two = reaches_staging(project)
      goes_live(project)

      assert Releases.rollback(actor(:viewer), project, 1) == {:error, :forbidden}
      assert {:error, "Production has changed" <> _} = Releases.rollback(actor(), project, 2)
      :ok = Releases.rollback(actor(:developer), project, 1)
      assert desired().production.digest == Repo.get_by!(Release, number: 1).digest
      assert [{2, :live}, {1, :retired}] = states(project)
      site_is(project, :production, :healthy)
      assert [{2, :retired}, {1, :live}] = states(project)
      assert {:ok, %{number: 2}} = Releases.rollback_target(project)

      # The change is not in production any more, so the next release lists it again.
      merge_change(project, %{"b.py" => "1"})
      assert list(reaches_staging(project)) == "0001, 0002"

      :ok = Releases.rollback(actor(), project, 2)
      assert desired().production.digest == two.digest
      site_is(project, :production, :healthy)
      assert [{3, :waiting}, {2, :live}, {1, :retired}] = states(project)
      assert {:ok, %{number: 1}} = Releases.rollback_target(project)
      assert list(newest(project)) == "0002"
      assert "Started a rollback to release 1" in actions(project)
    end

    test "leaves the live release running if it fails" do
      project = live_project()
      merge_change(project, %{"a.py" => "1"})
      reaches_staging(project)
      goes_live(project)
      before = desired().production
      :ok = Releases.rollback(actor(), project, 1)
      site_is(project, :production, :failed, "gone")
      assert [{2, :live}, {1, :retired}] = states(project)
      assert desired().production == before
      # The failed attempt was never live, so the target is the same.
      assert {:ok, %{number: 1}} = Releases.rollback_target(project)
      :ok = Releases.rollback(actor(), project, 1)
    end

    test "skips a release that never went live" do
      project = live_project()
      merge_change(project, %{"a.py" => "1"})
      reaches_staging(project)
      merge_change(project, %{"b.py" => "1"})
      reaches_staging(project)
      goes_live(project)
      assert {:ok, %{number: 1}} = Releases.rollback_target(project)

      assert Releases.label(Releases.changes_lost(Repo.get_by!(Release, number: 1))) ==
               "0001, 0002"
    end
  end

  describe "trying again" do
    test "after a build failure runs CI again on the same commit" do
      project = live_project()
      merge_change(project, %{"a.py" => "1"})
      %{commit: commit} = release = newest(project)
      Fake.set_ci(repo(project), commit, %{id: 90, completed: true})
      Fake.set_log("the test broke")
      main_ends(project, commit, :failure)
      run_jobs()
      assert %{state: :failed, failure: :build} = newest(project)
      assert Releases.result(release).error =~ "the test broke"
      assert [%{number: 2}] = Inbox.releases()

      assert Releases.retry(actor(:viewer), release) == {:error, :forbidden}
      :ok = Releases.retry(actor(:developer), release)
      assert %{state: :building, failure: nil, error: nil} = newest(project)
      assert {:rerun, [repo(project), 90]} in Fake.calls()
      assert Inbox.releases() == []

      # GitHub can still describe the attempt before this one.
      run_jobs()
      assert %{state: :building} = newest(project)
      assert %{state: :waiting} = reaches_staging(project)
      assert {:error, _} = Releases.retry(actor(), release)
    end

    test "after a staging failure uses the image that exists" do
      project = live_project()
      merge_change(project, %{"a.py" => "1"})
      release = newest(project)
      main_ends(project, release.commit)
      before = Releases.environment(project, :staging).deployment_id
      live = Repo.get_by!(Release, number: 1)
      site_is(project, :staging, :failed, "no module web")
      assert %{state: :failed, failure: :staging, error: "no module web"} = newest(project)
      # Staging goes back to what worked.
      assert desired().staging.digest == live.digest

      :ok = Releases.retry(actor(), release)
      refute Enum.any?(Fake.calls(), &(elem(&1, 0) == :rerun))
      assert desired().staging.digest == digest(release.commit)
      # A new deployment starts new pods, even though the image is the same.
      assert Releases.environment(project, :staging).deployment_id != before
      site_is(project, :staging, :healthy)
      assert %{state: :waiting} = newest(project)
    end

    test "of the first release still needs no approval" do
      project = project()
      main_ends(project, newest(project).commit)
      site_is(project, :staging, :failed, "x")
      assert %{staging: nil, production: nil} = desired()
      :ok = Releases.retry(actor(), newest(project))
      site_is(project, :staging, :healthy)
      assert desired().production
    end

    test "waits until the CI run that failed has ended, and takes one that someone started on GitHub" do
      project = project()
      %{commit: commit} = release = newest(project)
      # The run reports a few seconds before it ends.
      Fake.set_ci(repo(project), commit, %{id: 90, completed: false})
      main_ends(project, commit, :failure)
      assert {:error, "GitHub is still ending" <> _} = Releases.retry(actor(), release)
      assert newest(project).state == :failed

      Fake.set_ci(repo(project), commit, %{id: 90, completed: true})
      :ok = Releases.retry(actor(), release)
      main_ends(project, commit, :failure)
      Fake.set_ci(repo(project), commit, %{id: 90, completed: false, attempt: 2})
      assert {:error, "GitHub is still ending" <> _} = Releases.retry(actor(), release)

      Fake.set_ci(repo(project), commit, %{id: 90, completed: false, attempt: 3})
      :ok = Releases.retry(actor(), release)
      assert newest(project).state == :building
      assert Enum.count(Fake.calls(), &(elem(&1, 0) == :rerun)) == 1
    end

    test "changes nothing if GitHub does not answer" do
      project = project()
      %{commit: commit} = release = newest(project)
      main_ends(project, commit, :failure)
      assert {:error, "GitHub no longer has" <> _} = Releases.retry(actor(), release)
      Fake.set_ci(repo(project), commit, %{id: 90, completed: true})
      Fake.fail(:rerun)
      assert {:error, "GitHub answered 500"} = Releases.retry(actor(), release)
      assert newest(project).state == :failed
    end
  end

  for check <- [:success, :failure] do
    test "the app stops between a merge and its release while CI ends with #{check}, and the retried job creates the release" do
      project = live_project()
      change = ready_to_merge(project)
      # GitHub merges, and the app stops before it can record that.
      Repo.update_all(Pumphouse.Changes.Change, set: [state: :merging])
      :ok = Fake.report_ready(%{id: repo(project)}, change.head_commit, true)

      {:ok, commit} =
        Fake.merge_pull(%{id: repo(project)}, change.pull_number, change.head_commit)

      main_ends(project, commit, unquote(check))
      assert [{1, :live}] = states(project)

      :ok = Changes.sync_all()
      run_jobs()
      assert reload(change).state == :merged
      assert newest(project).commit == commit

      # The result that was already there is used.
      case unquote(check) do
        :success ->
          assert [{2, :building}, {1, :live}] = states(project)
          assert desired().staging.digest == digest(commit)

        :failure ->
          assert [{2, :failed}, {1, :live}] = states(project)
      end

      assert merge(project) == :ok
      assert length(states(project)) == 2
    end
  end

  test "CI for a release ends without a report while the app is down, and the release fails" do
    project = project()
    commit = newest(project).commit
    Fake.set_ci(repo(project), commit, %{id: 9, completed: false})
    :ok = Releases.sync_all()
    run_jobs()
    assert [{1, :building}] = states(project)
    Fake.set_ci(repo(project), commit, %{id: 9, completed: true})
    :ok = Releases.sync_all()
    run_jobs()
    assert [{1, :failed}] = states(project)
    assert %{failure: :build, error: "CI ended without reporting" <> _} = newest(project)
    assert :ok = Releases.retry(actor(), newest(project))
    assert [{1, :building}] = states(project)
  end

  test "GitHub's event about CI on main leads to the same check" do
    project = project()
    Fake.set_ci(repo(project), newest(project).commit, %{id: 9, completed: true})

    event =
      &Pumphouse.Webhooks.handle("workflow_run", %{
        "workflow_run" => %{"head_branch" => "main"},
        "repository" => %{"id" => &1}
      })

    assert event.(1) == :ignored
    assert event.(repo(project)) == :ok
    run_jobs()
    assert [{1, :failed}] = states(project)
    assert event.(repo(project)) == :ignored
  end

  test "production never runs an image that staging has not run, whatever happens" do
    project = live_project()

    check = fn ->
      for %{kind: :production, release: release} <-
            Repo.all(from d in Deployment, preload: :release) do
        staged =
          Repo.exists?(
            from d in Deployment,
              where: d.release_id == ^release.id and d.kind == :staging and d.state == :healthy
          )

        assert staged
        assert release.digest == digest(release.commit)
      end

      if production = desired().production do
        deployment = Repo.preload(Repo.get!(Deployment, production.deployment), :release)
        assert production.digest == deployment.release.digest
      end
    end

    for n <- 1..3 do
      merge_change(project, %{"f#{n}.py" => "1"})
      check.()
      reaches_staging(project)
      check.()
      :ok = approve(newest(project))
      check.()
      site_is(project, :production, if(n == 2, do: :failed, else: :healthy))
      check.()
    end

    {:ok, %{number: number}} = Releases.rollback_target(project)
    :ok = Releases.rollback(actor(), project, number)
    check.()
  end

  test "work that had not finished before an offline period counts as failed and can be tried again" do
    project = live_project()
    building = live_project("blog")
    merge_change(project, %{"a.py" => "1"})
    reaches_staging(project)
    goes_live(project)
    merge_change(building, %{"a.py" => "1"})
    live = desired().production
    :ok = Releases.rollback(actor(), project, 1)

    :ok = Releases.came_back()
    # The same images run as before, and a rollback works again.
    assert desired().production == live
    assert [{2, :live}, {1, :retired}] = states(project)

    assert [%{state: :failed, error: "Pumphouse was taken offline" <> _} | _] =
             Releases.deployments(project, :production)

    assert [{2, :failed}, {1, :live}] = states(building)

    # Nothing is known about a site until the controller has looked at it again.
    assert %{projects: [%{name: "blog", unhealthy_sites: sites}, _]} = Installation.describe()
    assert Enum.sort(sites) == [:production, :staging]
    for p <- [project, building], kind <- [:staging, :production], do: site_is(p, kind, :healthy)
    assert Enum.all?(Installation.describe().projects, &(&1.unhealthy_sites == []))
    :ok = Releases.rollback(actor(), project, 1)
    site_is(project, :production, :healthy)
    assert [{2, :retired}, {1, :live}] = states(project)

    # CI finished on its own while the app was away, so its image can be used right away.
    main_ends(building, newest(building).commit)
    assert [{2, :failed}, {1, :live}] = states(building)
    :ok = Releases.retry(actor(), newest(building))
    assert [{2, :building}, {1, :live}] = states(building)
    assert desired("blog").staging.digest == newest(building).digest
  end

  test "deleting a project with a live release leaves nothing behind" do
    project = live_project()
    merge_change(project, %{"a.py" => "1"})
    reaches_staging(project)
    other = live_project("blog")
    :ok = approve(newest(project))
    production = Releases.environment(project, :production).deployment_id
    :ok = Projects.delete(actor(), project, "shop")
    assert %{deleting: true, staging: nil, production: nil, previews: []} = desired()

    # A report that was on its way is too late.
    report(
      sites: [
        %{project: "shop", environment: "production", deployment: production, state: "healthy"}
      ]
    )

    assert newest(project).state == :waiting
    report(projects: [%{name: "shop", repo_id: repo(project), state: "removed"}])
    run_jobs()
    assert Projects.get("shop") == nil

    for table <- [Release, Deployment, Environment, History, Result],
        do: assert(Repo.all(from r in table, select: r.project_id, distinct: true) == [other.id])

    assert Repo.aggregate(Pumphouse.Releases.ReleaseChange, :count) == 0
    # The name starts again from the first release.
    assert [{1, :building}] = states(project())
  end

  describe "an upgrade of the shared workflow" do
    @new String.duplicate("b", 40)

    defp upgrade do
      Config.put(%{Config.get() | accepted_workflow: @new})
      Projects.upgrade_workflows()
      run_jobs()
    end

    test "creates no release, and releases that are built can still be deployed and rolled back to" do
      project = live_project()
      merge_change(project, %{"a.py" => "1"})
      release = reaches_staging(project)
      open = change(project, "Something else")
      upgrade()
      project = Projects.get("shop")
      assert project.workflow_version == @new

      # CI also runs for the upgrade's own commit.
      main_ends(project, Fake.repo(repo(project)).branches["main"])
      assert [{2, :waiting}, {1, :live}] = states(project)
      assert desired().staging.digest == release.digest
      :ok = approve(release)
      site_is(project, :production, :healthy)
      :ok = Releases.rollback(actor(), project, 1)
      site_is(project, :production, :healthy)
      assert [{2, :retired}, {1, :live}] = states(project)
      assert reload(open).state == :open
    end

    for way <- [:failed, :running] do
      test "stops a release whose build was #{way} from being built again" do
        project = live_project()
        merge_change(project, %{"a.py" => "1"})
        %{commit: commit} = release = newest(project)
        Fake.set_ci(repo(project), commit, %{id: 90, completed: true})
        if unquote(way) == :failed, do: main_ends(project, commit, :failure)
        upgrade()

        # The old version's result is refused, so all that is left is that the run ended.
        claims = %{"repository_id" => "#{repo(project)}", "job_workflow_sha" => "old"}
        assert {:error, _} = CI.authorize(claims, project, "main", commit)
        Releases.sync_all()
        run_jobs()
        assert [{2, :failed}, {1, :live}] = states(project)

        assert {:error, "This release cannot be built again" <> _} =
                 Releases.retry(actor(), release)

        refute Enum.any?(Fake.calls(), &(elem(&1, 0) == :rerun))
      end
    end

    test "does not stop a release that failed in staging from using its image" do
      project = live_project()
      merge_change(project, %{"a.py" => "1"})
      main_ends(project, newest(project).commit)
      site_is(project, :staging, :failed, "x")
      upgrade()
      :ok = Releases.retry(actor(), newest(project))
      site_is(project, :staging, :healthy)
      assert newest(project).state == :waiting
    end

    test "lets an open change merge after a rebase, and its release is built by the new version" do
      project = live_project()
      change = project |> change_with_pull() |> ci_passes() |> review_finishes()
      upgrade()

      assert {:ok, :rechecking} = Changes.approve(actor(), change, :test, change.head_commit)
      change = rebase_finishes(change)
      run_jobs()
      change |> ci_passes() |> review_finishes() |> approve_all()
      run_jobs()
      assert reload(change).state == :merged
      assert %{number: 2, workflow_version: @new} = newest(project)
    end
  end
end
