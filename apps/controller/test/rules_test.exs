defmodule Controller.RulesTest do
  use ExUnit.Case, async: true
  alias Controller.{FakeWorld, Rules}
  alias Controller.Templates.{Project, Run}
  alias Protocol.ClusterState

  @digest "sha256:" <> String.duplicate("a", 64)

  setup do
    {_world, config} = FakeWorld.start()

    project = %ClusterState.Project{
      name: "shop",
      repo_id: 7,
      deleting: false,
      size: :small,
      replicas: 1,
      previews: [],
      closed: []
    }

    preview = %ClusterState.Preview{
      change: "0001",
      digest: @digest,
      health_path: "/",
      asleep: false
    }

    site = %ClusterState.Site{deployment: 1, digest: @digest, health_path: "/", asleep: false}
    run = %ClusterState.Run{id: 1, project: "shop", change: "0001", sandbox: true}

    %{
      config: config,
      sandbox: Run.sandbox(run, config),
      deployment: hd(Project.preview(project, preview, config)),
      production: hd(Project.site(project, :production, site, config)),
      objects:
        Project.objects(project, :small) ++
          Project.preview(project, preview, config) ++
          Project.site(project, :staging, site, config) ++
          Project.site(project, :production, site, config) ++
          Run.rules(run) ++
          [Run.sandbox(run, config), Run.runner(run, "10.0.0.1", "token", config)]
    }
  end

  test "every template passes", %{objects: objects, config: config} do
    for object <- objects, do: assert(Rules.check(object, config) == :ok)
  end

  test "a project's name can look like a namespace", %{config: config} do
    for name <- ["p-p-x", "preview", "a-production"] do
      project = %ClusterState.Project{
        name: name,
        repo_id: 7,
        deleting: false,
        size: :extra_large,
        replicas: 5,
        previews: [],
        closed: []
      }

      preview = %ClusterState.Preview{
        change: "0001",
        digest: @digest,
        health_path: "/",
        asleep: false
      }

      site = %ClusterState.Site{deployment: 1, digest: @digest, health_path: "/", asleep: true}

      for object <-
            Project.objects(project, :small) ++
              Project.preview(project, preview, config) ++
              Project.site(project, :production, site, config),
          do: assert(Rules.check(object, config) == :ok)
    end
  end

  test "requests outside the templates are refused", %{
    sandbox: sandbox,
    deployment: deployment,
    production: production,
    config: config
  } do
    pod = [:spec, :template, :spec]
    container = &put_in(&1, [:spec, :containers], [Map.merge(hd(&1.spec.containers), &2)])

    refused = [
      put_in(sandbox.metadata.namespace, "app"),
      put_in(sandbox.metadata.namespace, "p-shop-preview"),
      put_in(sandbox.metadata.name, "other"),
      put_in(sandbox.spec.runtimeClassName, "runc"),
      put_in(sandbox.spec.automountServiceAccountToken, true),
      put_in(sandbox.spec.securityContext.runAsNonRoot, false),
      container.(sandbox, %{image: "docker.io/evil"}),
      container.(sandbox, %{
        securityContext: %{allowPrivilegeEscalation: true, capabilities: %{drop: ["ALL"]}}
      }),
      container.(sandbox, %{
        securityContext: %{
          allowPrivilegeEscalation: false,
          capabilities: %{drop: ["ALL"], add: ["NET_ADMIN"]}
        }
      }),
      put_in(deployment.metadata.namespace, "edge"),
      put_in(deployment.metadata.namespace, "p-other-preview"),
      # A preview's image is not a release, and a release's image is not a preview.
      put_in(deployment.metadata, production.metadata),
      put_in(production.metadata, deployment.metadata),
      put_in(production.metadata.namespace, "p-other-production"),
      put_in(production.metadata.name, "preview-0001"),
      put_in(deployment.metadata.name, "web"),
      put_in(deployment, pod ++ [:runtimeClassName], "runc"),
      %{kind: "Namespace", metadata: %{name: "app"}},
      %{kind: "Secret", metadata: %{name: "project", namespace: "p-shop-preview"}},
      %{kind: "ConfigMap", metadata: %{name: "other", namespace: "edge"}},
      %{kind: "NetworkPolicy", metadata: %{name: "default", namespace: "app"}},
      %{kind: "Service", metadata: %{name: "app", namespace: "app"}}
    ]

    for object <- refused do
      assert {:error, "The controller refused this because " <> _} = Rules.check(object, config)
    end

    assert {:error, _} = Rules.check_delete("Namespace", nil, "app")
    assert {:error, _} = Rules.check_delete("ConfigMap", "edge", "routes")
    assert {:error, _} = Rules.check_delete("Pod", "controller", "run-1-sandbox")
  end
end
