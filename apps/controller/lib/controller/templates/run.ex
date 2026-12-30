defmodule Controller.Templates.Run do
  @moduledoc "A run's sandbox and runner, and the network rules that pair them. Neither pod restarts."
  alias Controller.Config
  alias Controller.Templates.Pod
  alias Protocol.ClusterState.Run

  @spot %{"cloud.google.com/gke-spot" => "true"}

  def sandbox_name(id), do: "run-#{id}-sandbox"
  def runner_name(id), do: "run-#{id}-runner"
  def rule_names(id), do: ["run-#{id}-in", "run-#{id}-out"]

  def rules(%Run{id: id}) do
    sandbox = %{podSelector: %{matchLabels: labels(id, "sandbox")}}
    runner = %{podSelector: %{matchLabels: labels(id, "runner")}}
    ports = [%{port: 8080, protocol: "TCP"}]

    [
      rule("run-#{id}-in", id, sandbox, "Ingress", %{ingress: [%{from: [runner], ports: ports}]}),
      rule("run-#{id}-out", id, runner, "Egress", %{egress: [%{to: [sandbox], ports: ports}]})
    ]
  end

  def sandbox(%Run{id: id}, %Config{} = config) do
    container = %{
      name: "sandbox",
      image: config.sandbox_image,
      ports: [%{containerPort: 8080}],
      env: Pod.proxy_variables(config),
      readinessProbe: %{httpGet: %{path: "/health", port: 8080}, periodSeconds: 2}
    }

    pod(
      sandbox_name(id),
      id,
      "sandbox",
      Pod.spec(container, Pod.resources("1", "4Gi", "5Gi"), %{
        restartPolicy: "Never",
        nodeSelector: @spot
      })
    )
  end

  def runner(%Run{id: id, project: project, change: change}, address, token, %Config{} = config)
      when (is_binary(address) or is_nil(address)) and is_binary(token) do
    variables =
      [
        {"APP_URL", config.app_url},
        {"RUN_PATH", "/api/projects/#{project}/changes/#{change}/runs/#{id}"},
        {"RUN_TOKEN", token},
        {"GOOGLE_PROJECT", config.google_project}
      ] ++ if(address, do: [{"SANDBOX_URL", "http://#{address}:8080"}], else: [])

    container = %{
      name: "runner",
      image: config.runner_image,
      env: for({name, value} <- variables, do: %{name: name, value: value})
    }

    pod(
      runner_name(id),
      id,
      "runner",
      Pod.spec(container, Pod.resources("500m", "1Gi", "1Gi"), %{
        restartPolicy: "Never",
        serviceAccountName: "runner",
        nodeSelector: @spot
      })
    )
  end

  defp pod(name, id, role, spec) do
    %{
      apiVersion: "v1",
      kind: "Pod",
      metadata: %{name: name, namespace: "runs", labels: labels(id, role)},
      spec: spec
    }
  end

  defp rule(name, id, selector, direction, rules) do
    %{
      apiVersion: "networking.k8s.io/v1",
      kind: "NetworkPolicy",
      metadata: %{name: name, namespace: "runs", labels: %{run: "#{id}"}},
      spec: selector |> Map.put(:policyTypes, [direction]) |> Map.merge(rules)
    }
  end

  defp labels(id, role), do: %{run: "#{id}", role: role}
end
