defmodule Controller.Templates.Project do
  @moduledoc "A project's namespaces with their quotas and network rules, and its previews."
  alias Controller.Config
  alias Controller.Templates.Pod
  alias Protocol.ClusterState.{Preview, Project}
  alias Protocol.SiteSize

  @environments [:preview, :staging, :production]
  @labels %{"managed-by" => "pumphouse"}

  def namespaces(name), do: for(e <- @environments, do: namespace(name, e))

  def namespace(name, environment) when is_binary(name) and environment in @environments,
    do: "p-#{name}-#{environment}"

  @doc "The quota can be for a larger size than the project's own while its pods are being replaced."
  def objects(%Project{} = project, quota_size) when is_atom(quota_size) do
    Enum.flat_map(@environments, fn environment ->
      namespace = namespace(project.name, environment)
      metadata = %{name: "project", namespace: namespace, labels: @labels}

      [
        %{
          apiVersion: "v1",
          kind: "Namespace",
          metadata: %{
            name: namespace,
            labels:
              Map.merge(@labels, %{
                "project" => project.name,
                "repo-id" => "#{project.repo_id}",
                "proxy-client" => "yes",
                "pod-security.kubernetes.io/enforce" => "restricted"
              })
          }
        },
        %{
          apiVersion: "v1",
          kind: "ResourceQuota",
          metadata: metadata,
          spec: %{hard: quota(environment, quota_size)}
        },
        # The rule selects every pod, so anything it does not list is refused.
        %{
          apiVersion: "networking.k8s.io/v1",
          kind: "NetworkPolicy",
          metadata: metadata,
          spec: %{
            podSelector: %{},
            policyTypes: ["Ingress", "Egress"],
            ingress: [
              %{
                from: [
                  %{
                    namespaceSelector: %{matchLabels: %{"kubernetes.io/metadata.name" => "edge"}},
                    podSelector: %{matchLabels: %{app: "caddy"}}
                  }
                ],
                ports: [%{port: 8080, protocol: "TCP"}]
              }
            ],
            egress: [Pod.to_proxy()]
          }
        }
      ]
    end)
  end

  defp quota(environment, size) do
    pods = if environment == :preview, do: 20, else: 2

    %{
      "pods" => "#{pods}",
      "requests.cpu" => "#{pods * 2 * SiteSize.millicores(size)}m",
      "requests.memory" => "#{pods * SiteSize.mebibytes(size)}Mi",
      "services.loadbalancers" => "0",
      "services.nodeports" => "0",
      "persistentvolumeclaims" => "0"
    }
  end

  def preview_name(change) when is_binary(change), do: "preview-" <> change

  def preview(%Project{name: project, size: size}, %Preview{} = preview, %Config{} = config) do
    metadata = %{
      name: preview_name(preview.change),
      namespace: namespace(project, :preview),
      labels: Map.merge(@labels, %{"project" => project, "change" => preview.change})
    }

    selector = %{"app" => metadata.name}

    resources =
      Pod.resources("#{SiteSize.millicores(size)}m", "#{SiteSize.mebibytes(size)}Mi", "1Gi")

    container = %{
      name: "web",
      image: "#{Config.registry_host(config)}/p-#{project}-previews/web@#{preview.digest}",
      ports: [%{containerPort: 8080}],
      env: [%{name: "PORT", value: "8080"} | Pod.proxy_variables(config)],
      readinessProbe: %{
        httpGet: %{path: preview.health_path, port: 8080},
        periodSeconds: 5,
        timeoutSeconds: 5
      }
    }

    [
      %{
        apiVersion: "apps/v1",
        kind: "Deployment",
        metadata: metadata,
        spec: %{
          replicas: 1,
          revisionHistoryLimit: 0,
          # A pod can wait minutes for a new node before it can start.
          progressDeadlineSeconds: 900,
          strategy: %{rollingUpdate: %{maxUnavailable: 0, maxSurge: 1}},
          selector: %{matchLabels: selector},
          template: %{
            metadata: %{
              labels: metadata.labels |> Map.merge(selector) |> Map.put("size", "#{size}")
            },
            spec: Pod.spec(container, resources)
          }
        }
      },
      %{
        apiVersion: "v1",
        kind: "Service",
        metadata: metadata,
        spec: %{selector: selector, ports: [%{port: 80, targetPort: 8080, protocol: "TCP"}]}
      }
    ]
  end
end
