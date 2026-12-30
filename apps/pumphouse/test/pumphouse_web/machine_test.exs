defmodule PumphouseWeb.MachineTest do
  use Pumphouse.Case
  alias Pumphouse.{Changes, CI, Config, Projects, Runs}
  alias Pumphouse.CI.Result

  @digest "sha256:" <> String.duplicate("d", 64)

  defp main(token), do: token |> json() |> put_req_header("x-pumphouse-worker", "worker-secret")

  defp internal(token, verb, path, body \\ nil),
    do:
      dispatch(json(token), PumphouseWeb.InternalEndpoint, verb, path, body && JSON.encode!(body))

  defp result(commit),
    do: %{
      "commit" => commit,
      "check" => "success",
      "image" => "success",
      "publish" => "success",
      "digest" => @digest
    }

  test "CI results count only from the shared workflow, the right repo, and the right commit" do
    project = project()
    change = agent_finishes(change_at(project, :code), %{"app.py" => "x"})
    run_jobs()
    commit = change.head_commit
    path = "/api/projects/shop/changes/0001/results"

    post_result = fn claims, body ->
      project
      |> ci_token("changes/0001", commit, claims)
      |> main()
      |> post(path, JSON.encode!(body))
    end

    refused = [
      %{"repository_id" => "1"},
      %{"sha" => String.duplicate("e", 40)},
      %{"ref" => "refs/heads/main"},
      %{"ref" => "refs/heads/changes/0002"},
      %{"event_name" => "pull_request"},
      %{"job_workflow_ref" => String.replace(Config.workflow_ref(Config.get()), "a", "b")},
      %{"job_workflow_sha" => String.duplicate("b", 40)},
      %{
        "job_workflow_ref" =>
          "example-org/shop/.github/workflows/project-ci.yml@" <> Config.get().accepted_workflow
      }
    ]

    for claims <- refused,
        do: assert(post_result.(claims, result(commit)).status == 403, inspect(claims))

    # A token that is not accepted learns nothing about which changes exist.
    for {claims, status} <- [{%{"repository_id" => "1"}, 403}, {%{}, 404}] do
      token = ci_token(project, "changes/0099", commit, claims)
      body = JSON.encode!(result(commit))
      assert post(main(token), "/api/projects/shop/changes/0099/results", body).status == status
    end

    assert post_result.(%{}, result(String.duplicate("e", 40))).status == 403
    assert post_result.(%{}, Map.put(result(commit), "approve", true)).status == 403
    assert Repo.aggregate(Result, :count) == 0
    assert post_result.(%{}, result(commit)).status == 204
    assert CI.result(reload(change)).state == :passed
    assert reload(change).preview
  end

  test "a report for a release names its commit or its number, and takes it to staging" do
    project = project()
    commit = Pumphouse.Releases.newest(project.id).commit

    send_report = fn commit, release ->
      body = JSON.encode!(result(commit))
      path = "/api/projects/shop/releases/#{release}"
      (project |> ci_token("main", commit) |> main() |> patch(path, body)).status
    end

    # The number has to belong to the commit that the token is for.
    assert send_report.(String.duplicate("e", 40), "1") == 404
    assert send_report.(commit, "2") == 404
    assert send_report.(commit, String.duplicate("e", 40)) == 404
    assert %{projects: [%{staging: nil}]} = Pumphouse.Cluster.desired()
    assert send_report.(commit, "1") == 204
    assert %{projects: [%{staging: %{digest: @digest}}]} = Pumphouse.Cluster.desired()
    assert send_report.(commit, commit) == 204
    assert Repo.aggregate(Pumphouse.Releases.Deployment, :count) == 1
  end

  test "a report for a commit on main without a release is recorded and changes nothing else" do
    project = project()
    commit = String.duplicate("e", 40)
    path = "/api/projects/shop/releases/#{commit}"

    assert (project
            |> ci_token("changes/0001", commit)
            |> main()
            |> patch(path, JSON.encode!(result(commit)))).status == 403

    assert (project
            |> ci_token("main", commit)
            |> main()
            |> patch(path, JSON.encode!(result(commit)))).status == 204

    assert %Result{state: :passed, change_id: nil} = Repo.one(Result)

    assert %{projects: [%{previews: [], staging: nil, production: nil}]} =
             Pumphouse.Cluster.desired()

    assert [%{number: 1, state: :building}] = Pumphouse.Releases.list(project)
  end

  test "a pull request from a fork is ignored" do
    project = project()
    change(project)

    event = fn repo_id ->
      Pumphouse.Webhooks.handle("pull_request", %{
        "action" => "opened",
        "pull_request" => %{"head" => %{"ref" => "changes/0001", "repo" => %{"id" => repo_id}}}
      })
    end

    assert event.(project.github_repo_id + 1) == :ignored
    assert event.(project.github_repo_id) == :ok
  end

  test "webhooks need GitHub's signature" do
    project = project()
    change = change(project)
    Fake.push(project.github_repo_id, "changes/0001", %{"changes/0001/intent.md" => "# Pushed"})

    body =
      JSON.encode!(%{ref: "refs/heads/changes/0001", repository: %{id: project.github_repo_id}})

    sign = &("sha256=" <> Base.encode16(:crypto.mac(:hmac, :sha256, &1, body), case: :lower))

    send_event = fn signature ->
      visit()
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-github-event", "push")
      |> put_req_header("x-hub-signature-256", signature)
      |> post("/api/github-events", body)
    end

    assert send_event.(sign.("wrong")).status == 401
    assert send_event.("").status == 401
    assert send_event.(sign.("webhook-secret")).status == 204
    run_jobs()
    assert reload(change).intent_text == "# Pushed"
  end

  test "the controller reads what should run, and gets each first token once" do
    change = change(project())
    Runs.start_queued()
    run = Runs.active(change)
    token = Keys.issue(:controller)

    assert %{"runs" => [%{"id" => id, "project" => "shop", "change" => "0001"}]} =
             token |> internal(:get, "/api/cluster-state") |> json_response(200)

    assert id == run.id

    report = %{
      projects: [],
      previews: [],
      sites: [],
      runs: [%{id: id, sandbox: "ready", runner: "missing"}]
    }

    assert %{"tokens" => [%{"run" => ^id}]} =
             token |> internal(:patch, "/api/cluster-state", report) |> json_response(200)

    assert %{"tokens" => []} =
             token |> internal(:patch, "/api/cluster-state", report) |> json_response(200)

    assert internal(token, :patch, "/api/cluster-state", %{projects: 1}).status == 422
  end

  test "a runner reads, reports, and gets a token for its own repo" do
    project = project()
    change = change(project)
    {run, token} = start_run(change)
    path = "/api/projects/shop/changes/0001/runs/#{run.id}"

    assert %{"stage" => "intent", "history" => nil} =
             token |> internal(:get, path) |> json_response(200)

    assert %{"history" => ""} =
             token |> internal(:get, path <> "?history=true") |> json_response(200)

    assert %{"token" => github} =
             token |> internal(:post, path <> "/github-tokens") |> json_response(201)

    assert github == "ghs_fake#{project.github_repo_id}"

    assert internal(token, :patch, path, %{state: "approved", events: [], costs: []}).status ==
             422

    assert internal(token, :patch, path, %{state: "finished", events: [], costs: []}).status ==
             204

    assert internal(token, :get, path).status == 401
  end

  test "the owner's commands stop runs, check health, and delete a project" do
    project = project()
    change = change(project)
    start_run(change)
    owner = Keys.issue(:owner)

    assert %{"healthy" => true, "active_runs" => 1} =
             owner |> internal(:get, "/api/installation") |> json_response(200)

    assert %{"active_runs" => 0} =
             owner
             |> internal(:patch, "/api/installation", %{state: "going_offline"})
             |> json_response(200)

    assert Runs.latest(change).state == :interrupted
    assert [%{state: :building}] = Pumphouse.Releases.list(project)
    assert internal(owner, :patch, "/api/installation", %{state: "coming_back"}).status == 200
    assert [%{state: :failed}] = Pumphouse.Releases.list(project)
    :persistent_term.put({Pumphouse.Runs.Scheduler, :paused}, false)

    assert internal(owner, :delete, "/api/projects/shop", %{confirm: "nope"}).status == 422
    assert internal(owner, :delete, "/api/projects/none", %{confirm: "none"}).status == 404
    assert internal(owner, :delete, "/api/projects/shop", %{confirm: "shop"}).status == 202
    assert Projects.get("shop").state == :deleting
    assert Changes.list(project) != []
  end
end
