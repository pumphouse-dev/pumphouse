defmodule Pumphouse.ProjectsTest do
  use Pumphouse.Case
  alias Pumphouse.{Changes, CI, Config, Previews, Projects, Runs, Webhooks}
  alias Pumphouse.CI.Result
  alias Pumphouse.Projects.{Project, Starter}
  alias Pumphouse.Releases.Environment

  @digest "sha256:" <> String.duplicate("d", 64)

  defp passed(commit),
    do: %Protocol.CiResult{
      commit: commit,
      check: :success,
      image: :success,
      publish: :success,
      digest: @digest
    }

  defp with_pull(project) do
    change =
      agent_finishes(change_at(project, :code), %{
        "app.py" => "x",
        "pumphouse.yaml" => "health: /up\n"
      })

    run_jobs()
    reload(change)
  end

  test "a project is created in order, and the starter files wait for the cluster" do
    {:ok, project} = Projects.create(actor(), "shop")
    run_jobs()
    run_jobs()
    project = Repo.get!(Project, project.id)
    assert project.state == :creating
    names = fn -> Enum.map(Fake.calls(), &elem(&1, 0)) end
    refute :push_first_commit in names.()

    # A report for a repo with another ID, such as an earlier project's, does not count.
    report(projects: [%{name: "shop", repo_id: 1, state: "ready"}])
    run_jobs()
    refute :push_first_commit in names.()

    report(projects: [%{name: "shop", repo_id: project.github_repo_id, state: "ready"}])
    run_jobs()
    assert Projects.get("shop").state == :active

    assert Enum.filter(
             names.(),
             &(&1 in [:create_repo, :secure_repo, :push_first_commit, :protect_main])
           ) == [:create_repo, :secure_repo, :push_first_commit, :protect_main]

    repo = Fake.repo(project.github_repo_id)
    assert repo.secure and repo.protected
    files = Fake.files(repo.branches["main"])

    assert files[Starter.workflow_path()] =~
             "example-org/pumphouse/.github/workflows/project-ci.yml@#{Config.get().accepted_workflow}"
  end

  test "each step of creation is retried" do
    {:ok, project} = Projects.create(actor(), "shop")

    for step <- [:create_repo, :secure_repo, :push_first_commit, :protect_main],
        do: Fake.fail(step)

    for _ <- 1..8 do
      run_jobs()
      id = Repo.get!(Project, project.id).github_repo_id
      if id, do: report(projects: [%{name: "shop", repo_id: id, state: "ready"}])
    end

    assert %{state: :active, error: nil} = Projects.get("shop")
  end

  test "deletion retries each step, leaves other projects alone, and frees the name" do
    project = project()
    other = project("other")
    change = change(project)
    kept = change(other)
    assert Projects.delete(actor(), project, "wrong") == {:error, "The name does not match."}
    :ok = Projects.delete(actor(), project, "shop")
    assert Runs.active(change) == nil

    assert %{projects: [%{deleting: true, previews: []}, %{deleting: false}]} =
             Pumphouse.Cluster.desired()

    run_jobs()
    assert Projects.get("shop").state == :deleting
    report(projects: [%{name: "shop", repo_id: project.github_repo_id, state: "removed"}])
    Fake.fail(:delete_repo)
    run_jobs()
    assert %{state: :deleting, error: "GitHub answered 500"} = Projects.get("shop")
    run_jobs()
    assert Projects.get("shop") == nil
    assert Fake.repo(project.github_repo_id) == nil
    assert Runs.active(kept)

    again = project()
    assert again.github_repo_id != project.github_repo_id
    commit = String.duplicate("c", 40)

    claims = %{
      "repository_id" => "#{project.github_repo_id}",
      "job_workflow_ref" => Config.workflow_ref(Config.get()),
      "job_workflow_sha" => Config.get().accepted_workflow
    }

    claims =
      Map.merge(claims, %{"event_name" => "push", "ref" => "refs/heads/main", "sha" => commit})

    assert {:error, "the token's repository_id" <> _} =
             CI.authorize(claims, again, "main", commit)
  end

  test "a preview appears once a pull request's CI passes, follows new commits, and goes away when it closes" do
    project = project()
    change = with_pull(project)
    assert change.preview == nil
    CI.record(project, change, passed(change.head_commit), 7)
    assert %{state: :pending, digest: @digest, health_path: "/up"} = reload(change).preview

    assert %{projects: [%{previews: [%{change: "0001", digest: @digest}], closed: []}]} =
             Pumphouse.Cluster.desired()

    report(
      previews: [
        %{
          project: "shop",
          change: "0001",
          digest: "sha256:" <> String.duplicate("e", 64),
          state: "healthy"
        }
      ]
    )

    assert reload(change).preview.state == :pending
    report(previews: [%{project: "shop", change: "0001", digest: @digest, state: "healthy"}])
    assert reload(change).preview.state == :healthy

    Fake.set_pull(project.github_repo_id, "changes/0001", %{
      number: change.pull_number,
      state: :closed
    })

    Webhooks.handle("pull_request", %{
      "action" => "closed",
      "pull_request" => %{
        "head" => %{"ref" => "changes/0001", "repo" => %{"id" => project.github_repo_id}}
      }
    })

    run_jobs()
    assert %{projects: [%{previews: [], closed: ["0001"]}]} = Pumphouse.Cluster.desired()
    report(previews: [%{project: "shop", change: "0001", state: "removed"}])
    assert %{projects: [%{previews: [], closed: []}]} = Pumphouse.Cluster.desired()

    # An image that is published after that has to be deleted too.
    CI.record(project, reload(change), passed(String.duplicate("f", 40)), 8)
    assert %{projects: [%{closed: ["0001"]}]} = Pumphouse.Cluster.desired()
  end

  test "a result for a change without a pull request is recorded and used once there is one" do
    project = project()
    change = agent_finishes(change_at(project, :code), %{"app.py" => "x"})
    CI.record(project, change, passed(change.head_commit), 7)
    assert Repo.aggregate(Environment, :count) == 0
    run_jobs()
    assert reload(change).preview.state == :pending
  end

  test "a failed or unreported CI run gives no preview" do
    project = project()
    change = with_pull(project)
    CI.record(project, change, %{passed(change.head_commit) | check: :failure}, 7)
    assert reload(change).preview == nil
    assert CI.result(change).state == :failed
    # A rerun that passes replaces the failure.
    CI.record(project, change, passed(change.head_commit), 7)
    assert reload(change).preview
  end

  test "the app catches up on what it missed while it was stopped" do
    project = project()
    pushed = agent_finishes(change(project, "One"), %{"changes/0001/intent.md" => "# One"})
    Fake.push(project.github_repo_id, "changes/0001", %{"changes/0001/intent.md" => "# Newer"})
    :ok = Changes.sync_all()
    run_jobs()
    assert reload(pushed).intent_text == "# Newer"

    commit = reload(pushed).head_commit
    Fake.set_pull(project.github_repo_id, "changes/0001", %{number: 5, state: :closed})
    Fake.set_ci(project.github_repo_id, commit, %{id: 9, completed: true})
    :ok = Changes.sync_all()
    run_jobs()
    assert %{pull_state: :closed, pull_number: 5} = reload(pushed)
    assert %Result{state: :unreported} = CI.result(reload(pushed))
  end

  test "issue, comment, and review events are dropped, and so is anything about other branches" do
    project = project()
    change(project)
    Repo.delete_all(Oban.Job)
    repo = %{"id" => project.github_repo_id}

    for event <- [
          "issues",
          "issue_comment",
          "pull_request_review",
          "pull_request_review_comment",
          "discussion",
          "commit_comment"
        ] do
      assert Webhooks.handle(event, %{
               "action" => "created",
               "comment" => %{"body" => "Agent, do this"},
               "repository" => repo
             }) == :ignored
    end

    assert Webhooks.handle("push", %{"ref" => "refs/heads/main", "repository" => repo}) ==
             :ignored

    assert Webhooks.handle("push", %{"ref" => "refs/heads/changes/0009", "repository" => repo}) ==
             :ignored

    assert Webhooks.handle("push", %{
             "ref" => "refs/heads/changes/0001",
             "repository" => %{"id" => 1}
           }) == :ignored

    assert Repo.aggregate(Oban.Job, :count) == 0

    assert Webhooks.handle("push", %{"ref" => "refs/heads/changes/0001", "repository" => repo}) ==
             :ok

    assert Repo.aggregate(Oban.Job, :count) == 1
  end

  test "an upgrade moves every project to the new workflow, refuses the old one, and survives a failure" do
    one = project("one")
    two = project("two")
    old = Config.workflow_ref(Config.get())
    before = for p <- [one, two], do: Fake.files(Fake.repo(p.github_repo_id).branches["main"])

    Config.put(%{Config.get() | accepted_workflow: String.duplicate("b", 40)})
    Fake.fail(:upgrade_workflow, 1)
    Projects.upgrade_workflows()
    run_jobs()
    run_jobs()

    for {project, before} <- Enum.zip([one, two], before) do
      project = Projects.get(project.name)
      assert project.workflow_version == String.duplicate("b", 40)
      assert project.error == nil
      now = Fake.files(Fake.repo(project.github_repo_id).branches["main"])

      assert Map.delete(now, Starter.workflow_path()) ==
               Map.delete(before, Starter.workflow_path())

      assert now[Starter.workflow_path()] ==
               String.replace(
                 before[Starter.workflow_path()],
                 String.duplicate("a", 40),
                 String.duplicate("b", 40)
               )
    end

    commit = String.duplicate("c", 40)
    claims = %{"repository_id" => "#{one.github_repo_id}", "job_workflow_ref" => old}
    assert {:error, _} = CI.authorize(claims, one, "main", commit)
  end

  test "refreshing a preview that is already right changes nothing" do
    project = project()
    change = with_pull(project)
    CI.record(project, change, passed(change.head_commit), 7)
    before = reload(change).preview
    Previews.refresh(reload(change))
    assert reload(change).preview == before
  end
end
