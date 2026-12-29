defmodule Controller.Templates.Routes do
  @moduledoc "The router's configuration, which lists every hostname that leads somewhere."
  alias Controller.Config
  alias Controller.Templates.Project
  alias Protocol.ClusterState

  # Only the app may see what the Worker adds.
  @worker_headers ["X-Pumphouse-Worker", "X-Pumphouse-Address"]

  def config_map(%ClusterState{} = state, %Config{} = config) do
    %{
      apiVersion: "v1",
      kind: "ConfigMap",
      metadata: %{name: "routes", namespace: "edge"},
      data: %{"caddy.json" => state |> caddy(config) |> JSON.encode!()}
    }
  end

  def caddy(%ClusterState{projects: projects}, %Config{domain: domain}) do
    previews =
      for project <- projects, not project.deleting, preview <- project.previews do
        route(
          "#{project.name}--#{preview.change}.#{domain}",
          "#{Project.preview_name(preview.change)}.#{Project.namespace(project.name, :preview)}.svc.cluster.local:80",
          %{headers: %{request: %{delete: @worker_headers}}}
        )
      end

    # Every new preview replaces this table, which would otherwise close everyone's open pages.
    app =
      route("app." <> domain, "app.app.svc.cluster.local:4000", %{stream_close_delay: "8h"})

    %{
      admin: %{disabled: true},
      apps: %{
        http: %{
          servers: %{
            main: %{
              listen: [":8080"],
              automatic_https: %{disable: true},
              routes: [app | previews] ++ [%{handle: [page(404, "There is no site here.")]}],
              errors: %{
                routes: [%{handle: [page(502, "This site is starting or is not healthy.")]}]
              }
            }
          }
        }
      }
    }
  end

  defp route(host, address, options) do
    proxy =
      Map.merge(%{handler: "reverse_proxy", upstreams: [%{dial: address}]}, options)

    %{match: [%{host: [host]}], handle: [proxy], terminal: true}
  end

  defp page(status, text) do
    %{
      handler: "static_response",
      status_code: status,
      headers: %{"Content-Type" => ["text/html; charset=utf-8"], "Cache-Control" => ["no-store"]},
      body:
        ~s(<!doctype html><html lang="en"><title>Pumphouse</title><meta name="viewport" content="width=device-width"><body style="background:#0b0d0c;color:#e6e9e7;font:16px system-ui;display:grid;place-items:center;min-height:90vh"><p>#{text}</p></body></html>)
    }
  end
end
