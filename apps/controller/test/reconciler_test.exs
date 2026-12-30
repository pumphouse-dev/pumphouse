defmodule Controller.ReconcilerTest do
  use ExUnit.Case, async: true
  import ExUnit.CaptureLog
  alias Controller.{FakeWorld, Reconciler}
  alias Protocol.ClusterState
  alias Protocol.ClusterState.{Preview, Project, Run}

  @digest "sha256:" <> String.duplicate("a", 64)
  @token String.duplicate("t", 43)

  setup do
    {world, config} = FakeWorld.start()
    %{world: world, config: config, state: %Reconciler{config: config}}
  end

  defp want(world, fields) do
    FakeWorld.put(world, :desired, struct!(%ClusterState{projects: [], runs: []}, fields))
  end

  defp project(fields \\ []) do
    defaults = %Project{
      name: "shop",
      repo_id: 7,
      deleting: false,
      size: :small,
      previews: [],
      closed: []
    }

    struct!(defaults, fields)
  end

  defp run(id \\ 1, sandbox \\ true),
    do: %Run{id: id, project: "shop", change: "0001", sandbox: sandbox}

  defp token(world, id \\ 1) do
    FakeWorld.put(world, :tokens, [
      %Protocol.RunToken{run: id, token: @token, expires_at: "2030-01-01T00:00:00Z"}
    ])
  end

  defp ready(world, name, address \\ "10.1.2.3") do
    FakeWorld.change(world, "Pod", "runs", name, %{
      "status" => %{
        "phase" => "Running",
        "podIP" => address,
        "conditions" => [%{"type" => "Ready", "status" => "True"}]
      }
    })
  end

  defp ended(world, name),
    do: FakeWorld.change(world, "Pod", "runs", name, %{"status" => %{"phase" => "Failed"}})

  test "a run's sandbox comes first, and its runner gets the address and token once it is ready",
       %{world: world, state: state} do
    want(world, runs: [run()])
    token(world)
    state = Reconciler.reconcile(state)
    assert FakeWorld.names(world, "Pod") == ["run-1-sandbox"]
    assert FakeWorld.names(world, "NetworkPolicy") == ["run-1-in", "run-1-out"]

    state = Reconciler.reconcile(state)
    assert FakeWorld.names(world, "Pod") == ["run-1-sandbox"]

    ready(world, "run-1-sandbox")
    state = Reconciler.reconcile(state)
    runner = FakeWorld.object(world, "Pod", "runs", "run-1-runner")
    env = Map.new(hd(runner["spec"]["containers"])["env"], &{&1["name"], &1["value"]})
    assert env["RUN_TOKEN"] == @token
    assert env["SANDBOX_URL"] == "http://10.1.2.3:8080"
    assert env["RUN_PATH"] == "/api/projects/shop/changes/0001/runs/1"

    sandbox = FakeWorld.object(world, "Pod", "runs", "run-1-sandbox")
    refute inspect(sandbox) =~ @token

    assert sandbox["spec"]["restartPolicy"] == "Never" and
             runner["spec"]["restartPolicy"] == "Never"

    # Nothing is created twice.
    ready(world, "run-1-runner")
    FakeWorld.writes(world)
    Reconciler.reconcile(state)
    assert [] = for({:apply, {"Pod", _, _}} = write <- FakeWorld.writes(world), do: write)
    assert %{runs: [%{sandbox: :ready, runner: :running}]} = FakeWorld.report(world)
  end

  test "a run that needs no agent gets a runner alone, with nothing that it could reach",
       %{world: world, state: state} do
    want(world, runs: [run(1, false)])
    state = Reconciler.reconcile(state)
    assert FakeWorld.names(world, "Pod") == []
    assert %{runs: [%{sandbox: :none, runner: :missing}]} = FakeWorld.report(world)

    token(world)
    state = Reconciler.reconcile(state)
    assert FakeWorld.names(world, "Pod") == ["run-1-runner"]
    assert FakeWorld.names(world, "NetworkPolicy") == []
    runner = FakeWorld.object(world, "Pod", "runs", "run-1-runner")
    refute inspect(runner) =~ "SANDBOX_URL"

    ready(world, "run-1-runner")
    state = Reconciler.reconcile(state)
    assert %{runs: [%{sandbox: :none, runner: :running}]} = FakeWorld.report(world)

    ended(world, "run-1-runner")
    Reconciler.reconcile(state)
    assert %{runs: [%{sandbox: :none, runner: :ended}]} = FakeWorld.report(world)
    assert FakeWorld.names(world, "Pod") == ["run-1-runner"]
  end

  for app <- [:running, :stopped] do
    test "no sandbox is left behind after its runner is evicted, with the app #{app}",
         %{world: world, state: state} do
      want(world, runs: [run(1), run(2)])
      state = Reconciler.reconcile(state)

      for id <- [1, 2] do
        ready(world, "run-#{id}-sandbox")
        token(world, id)
        Reconciler.reconcile(state)
        ready(world, "run-#{id}-runner")
      end

      # One runner failed, and the other's node is gone along with its pod.
      ended(world, "run-1-runner")
      FakeWorld.remove(world, "Pod", "runs", "run-2-runner")
      if unquote(app) == :stopped, do: FakeWorld.put(world, :broken, ["app"])
      capture_log(fn -> Reconciler.reconcile(state) end)
      assert FakeWorld.names(world, "Pod") == ["run-1-runner"]

      if unquote(app) == :running,
        do: assert(Enum.map(FakeWorld.report(world).runs, & &1.runner) == [:ended, :ended])
    end
  end

  test "a run that is no longer active loses its pods and rules", %{world: world, state: state} do
    want(world, runs: [run(1), run(2)])
    state = Reconciler.reconcile(state)
    want(world, runs: [run(2)])
    state = Reconciler.reconcile(state)
    Reconciler.reconcile(state)
    assert FakeWorld.names(world, "Pod") == ["run-2-sandbox"]
    assert FakeWorld.names(world, "NetworkPolicy") == ["run-2-in", "run-2-out"]
  end

  test "an evicted sandbox is reported and not replaced", %{world: world, state: state} do
    want(world, runs: [run()])
    state = Reconciler.reconcile(state)
    ready(world, "run-1-sandbox")
    token(world)
    state = Reconciler.reconcile(state)
    ready(world, "run-1-runner")
    FakeWorld.remove(world, "Pod", "runs", "run-1-sandbox")
    Reconciler.reconcile(state)
    assert %{runs: [%{sandbox: :ended, runner: :running}]} = FakeWorld.report(world)
    assert FakeWorld.names(world, "Pod") == ["run-1-runner"]
  end

  test "a project gets three closed namespaces and two repositories that only its CI can publish to",
       %{world: world, state: state} do
    want(world, projects: [project()])
    state = Reconciler.reconcile(state)
    assert [%{state: :pending}] = FakeWorld.report(world).projects

    state = Enum.reduce(1..2, state, fn _, state -> Reconciler.reconcile(state) end)
    assert [%{state: :ready, error: nil}] = FakeWorld.report(world).projects

    assert FakeWorld.names(world, "Namespace") ==
             ~w(p-shop-preview p-shop-production p-shop-staging)

    for namespace <- FakeWorld.names(world, "Namespace") do
      assert FakeWorld.object(world, "ResourceQuota", namespace, "project")
      rule = FakeWorld.object(world, "NetworkPolicy", namespace, "project")["spec"]
      assert rule["podSelector"] == %{} and rule["policyTypes"] == ["Ingress", "Egress"]
    end

    pool =
      "principalSet://iam.googleapis.com/projects/1/locations/global/workloadIdentityPools/github"

    for {id, kind} <- [{"p-shop-previews", "preview"}, {"p-shop-releases", "release"}] do
      assert FakeWorld.get(world, :repositories)[id].policy["bindings"] == [
               %{
                 "role" => "roles/artifactregistry.writer",
                 "members" => ["#{pool}/attribute.#{kind}/7"]
               }
             ]
    end

    FakeWorld.writes(world)
    Reconciler.reconcile(state)
    assert FakeWorld.writes(world) == []
  end

  test "something deleted by mistake is created again", %{world: world, state: state} do
    want(world,
      projects: [project(previews: [%Preview{change: "0001", digest: @digest, health_path: "/"}])]
    )

    state = Reconciler.reconcile(state)
    FakeWorld.remove(world, "Deployment", "p-shop-preview", "preview-0001")
    FakeWorld.remove(world, "NetworkPolicy", "p-shop-preview", "project")
    Reconciler.reconcile(state)
    assert FakeWorld.object(world, "Deployment", "p-shop-preview", "preview-0001")
    assert FakeWorld.object(world, "NetworkPolicy", "p-shop-preview", "project")
  end

  test "a preview runs an exact image, has a route, and is healthy only when that image answers",
       %{world: world, state: state} do
    preview = %Preview{change: "0001", digest: @digest, health_path: "/health"}
    want(world, projects: [project(previews: [preview])])
    state = Enum.reduce(1..3, state, fn _, state -> Reconciler.reconcile(state) end)
    assert [%{state: :pending, digest: @digest}] = FakeWorld.report(world).previews

    deployment = FakeWorld.object(world, "Deployment", "p-shop-preview", "preview-0001")
    pod = deployment["spec"]["template"]["spec"]

    assert hd(pod["containers"])["image"] ==
             "us-central1-docker.pkg.dev/gp/p-shop-previews/web@" <> @digest

    routes = FakeWorld.object(world, "ConfigMap", "edge", "routes")["data"]["caddy.json"]
    assert routes =~ "shop--0001.example.com" and routes =~ "app.example.com"

    healthy = fn ->
      generation =
        FakeWorld.object(world, "Deployment", "p-shop-preview", "preview-0001")["metadata"][
          "generation"
        ]

      FakeWorld.change(world, "Deployment", "p-shop-preview", "preview-0001", %{
        "status" => %{
          "observedGeneration" => generation,
          "updatedReplicas" => 1,
          "availableReplicas" => 1,
          "replicas" => 1
        }
      })
    end

    healthy.()
    state = Reconciler.reconcile(state)
    assert [%{state: :healthy}] = FakeWorld.report(world).previews

    # A new image is pending until Kubernetes has seen it, even while the old one answers.
    newer = "sha256:" <> String.duplicate("b", 64)
    want(world, projects: [project(previews: [%{preview | digest: newer}])])
    state = Reconciler.reconcile(state)
    state = Reconciler.reconcile(state)
    assert [%{state: :pending, digest: ^newer}] = FakeWorld.report(world).previews
    healthy.()
    Reconciler.reconcile(state)
    assert [%{state: :healthy, digest: ^newer}] = FakeWorld.report(world).previews
  end

  test "a new size replaces a preview's pod, and the quota shrinks only once the old pod is gone",
       %{world: world, state: state} do
    preview = %Preview{change: "0001", digest: @digest, health_path: "/"}

    memory = fn ->
      FakeWorld.object(world, "ResourceQuota", "p-shop-preview", "project")["spec"]["hard"][
        "requests.memory"
      ]
    end

    # Kubernetes would create this pod from the deployment.
    pod = fn ->
      template =
        FakeWorld.object(world, "Deployment", "p-shop-preview", "preview-0001")["spec"][
          "template"
        ]

      metadata =
        Map.merge(template["metadata"], %{"name" => "web", "namespace" => "p-shop-preview"})

      Agent.update(world, fn s ->
        put_in(s.objects[{"Pod", "p-shop-preview", "web"}], %{
          "metadata" => metadata,
          "status" => %{}
        })
      end)

      hd(template["spec"]["containers"])["resources"]
    end

    want(world, projects: [project(previews: [preview], size: :large)])
    state = Reconciler.reconcile(state)
    assert %{"requests" => %{"cpu" => "500m", "memory" => "2048Mi"}} = pod.()
    assert memory.() == "#{20 * 2048}Mi"

    want(world, projects: [project(previews: [preview], size: :small)])
    state = Reconciler.reconcile(state)
    assert memory.() == "#{20 * 4096}Mi"

    assert %{"requests" => %{"cpu" => "50m"}, "limits" => %{"memory" => "256Mi"}} = pod.()
    Reconciler.reconcile(state)
    assert memory.() == "#{20 * 256}Mi"
  end

  test "a preview that keeps stopping is failed, with the end of its log", %{
    world: world,
    state: state
  } do
    want(world,
      projects: [project(previews: [%Preview{change: "0001", digest: @digest, health_path: "/"}])]
    )

    state = Reconciler.reconcile(state)
    deployment = FakeWorld.object(world, "Deployment", "p-shop-preview", "preview-0001")
    template = deployment["spec"]["template"]["metadata"]

    FakeWorld.change(world, "Deployment", "p-shop-preview", "preview-0001", %{
      "status" => %{"observedGeneration" => deployment["metadata"]["generation"]}
    })

    Agent.update(world, fn s ->
      put_in(s.objects[{"Pod", "p-shop-preview", "web"}], %{
        "metadata" => Map.merge(template, %{"name" => "web", "namespace" => "p-shop-preview"}),
        "status" => %{
          "containerStatuses" => [
            %{
              "restartCount" => 3,
              "ready" => false,
              "state" => %{"waiting" => %{"reason" => "CrashLoopBackOff"}},
              "lastState" => %{"terminated" => %{"exitCode" => 1, "message" => "no module web"}}
            }
          ]
        }
      })
    end)

    Reconciler.reconcile(state)
    assert [%{state: :failed, error: error}] = FakeWorld.report(world).previews
    assert error =~ "no module web"
  end

  test "a closed change loses its preview, its route, and only its own images",
       %{world: world, state: state} do
    preview = %Preview{change: "0001", digest: @digest, health_path: "/"}
    want(world, projects: [project(previews: [preview])])
    state = Enum.reduce(1..3, state, fn _, state -> Reconciler.reconcile(state) end)
    tag = &%{name: "x/packages/web/tags/#{&1}"}

    versions = [
      %{name: "x/versions/sha256:1", relatedTags: [tag.("0001-abc")]},
      %{name: "x/versions/sha256:2", relatedTags: [tag.("0001-def"), tag.("0002-abc")]},
      %{name: "x/versions/sha256:3", relatedTags: [tag.("0002-def")]}
    ]

    Agent.update(world, &put_in(&1.repositories["p-shop-previews"].versions, versions))
    want(world, projects: [project(closed: ["0001"])])
    state = Reconciler.reconcile(state)
    assert [%{state: :pending}] = FakeWorld.report(world).previews
    assert FakeWorld.names(world, "Deployment") == [] and FakeWorld.names(world, "Service") == []

    refute FakeWorld.object(world, "ConfigMap", "edge", "routes")["data"]["caddy.json"] =~
             "shop--0001"

    state = Reconciler.reconcile(state)
    Reconciler.reconcile(state)
    assert [%{state: :removed, change: "0001"}] = FakeWorld.report(world).previews

    assert [%{name: "x/versions/sha256:2", relatedTags: [_one]}, %{name: "x/versions/sha256:3"}] =
             FakeWorld.get(world, :repositories)["p-shop-previews"].versions
  end

  test "a deleted project leaves nothing, and deletion is retried until it works", %{
    world: world,
    state: state
  } do
    want(world, projects: [project(), project(name: "other", repo_id: 8)])
    state = Enum.reduce(1..3, state, fn _, state -> Reconciler.reconcile(state) end)
    want(world, projects: [project(deleting: true), project(name: "other", repo_id: 8)])
    FakeWorld.put(world, :broken, ["registry"])
    state = Reconciler.reconcile(state)

    assert [%{state: :pending, error: "Artifact Registry: 500 broken"}, _] =
             FakeWorld.report(world).projects

    FakeWorld.put(world, :broken, [])
    state = Reconciler.reconcile(state)
    Reconciler.reconcile(state)

    assert [%{state: :removed, name: "shop", repo_id: 7}, %{state: :ready}] =
             FakeWorld.report(world).projects

    assert FakeWorld.names(world, "Namespace") ==
             ~w(p-other-preview p-other-production p-other-staging)

    assert Map.keys(FakeWorld.get(world, :repositories)) == ~w(p-other-previews p-other-releases)
  end

  test "an image repository of an earlier project with the same name is not reused", %{
    world: world,
    state: state
  } do
    want(world, projects: [project(repo_id: 6)])
    state = Enum.reduce(1..3, state, fn _, state -> Reconciler.reconcile(state) end)
    want(world, projects: [project(repo_id: 7)])
    Reconciler.reconcile(state)
    assert [%{state: :pending, error: error}] = FakeWorld.report(world).projects
    assert error =~ "earlier project"
  end
end
