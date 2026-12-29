defmodule Controller.Templates.Pod do
  @moduledoc "What every sandbox, runner, and project pod has in common."
  alias Controller.Config

  def spec(container, resources, extra \\ %{}) do
    Map.merge(
      %{
        runtimeClassName: "gvisor",
        automountServiceAccountToken: false,
        enableServiceLinks: false,
        terminationGracePeriodSeconds: 10,
        securityContext: %{
          runAsNonRoot: true,
          runAsUser: 10001,
          seccompProfile: %{type: "RuntimeDefault"}
        },
        containers: [
          Map.merge(container, %{
            resources: resources,
            # The end of a failed container's log becomes part of its status.
            terminationMessagePolicy: "FallbackToLogsOnError",
            securityContext: %{allowPrivilegeEscalation: false, capabilities: %{drop: ["ALL"]}}
          })
        ]
      },
      extra
    )
  end

  def resources(cpu, memory, disk) do
    %{
      requests: %{:cpu => cpu, :memory => memory, "ephemeral-storage" => disk},
      limits: %{:memory => memory, "ephemeral-storage" => disk}
    }
  end

  @doc "Tells programs to use the outbound proxy, except for servers in their own pod."
  def proxy_variables(%Config{proxy_address: address}) do
    proxy = "http://#{address}:3128"

    for {name, value} <- [
          {"HTTPS_PROXY", proxy},
          {"https_proxy", proxy},
          {"NO_PROXY", "localhost,127.0.0.1,::1"},
          {"no_proxy", "localhost,127.0.0.1,::1"},
          {"NODE_USE_ENV_PROXY", "1"}
        ],
        do: %{name: name, value: value}
  end

  def to_proxy do
    %{
      to: [
        %{
          namespaceSelector: %{matchLabels: %{"kubernetes.io/metadata.name" => "egress"}},
          podSelector: %{matchLabels: %{app: "proxy"}}
        }
      ],
      ports: [%{port: 3128, protocol: "TCP"}]
    }
  end
end
