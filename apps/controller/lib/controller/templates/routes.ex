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
    sites = for project <- projects, not project.deleting, do: sites(project, domain)

    # Every new site replaces this table, which would otherwise close everyone's open pages.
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
              routes:
                [app | List.flatten(sites)] ++ [%{handle: [page(404, "There is no site here.")]}],
              errors: %{
                routes: [%{handle: [page(502, "This site is starting or is not healthy.")]}]
              }
            }
          }
        }
      }
    }
  end

  defp sites(project, domain) do
    own = "https://app.#{domain}/projects/#{project.name}"

    previews =
      for preview <- project.previews do
        site(
          preview,
          "#{project.name}--#{preview.change}.#{domain}",
          "#{Project.preview_name(preview.change)}.#{Project.namespace(project.name, :preview)}",
          "#{own}/changes/#{preview.change}/preview"
        )
      end

    others =
      for {kind, site, host} <- [
            {:staging, project.staging, "#{project.name}--staging.#{domain}"},
            {:production, project.production, "#{project.name}.#{domain}"}
          ],
          site != nil do
        service = "#{Project.site_name()}.#{Project.namespace(project.name, kind)}"
        site(site, host, service, "#{own}/environments/#{kind}")
      end

    previews ++ others
  end

  # The router answers for a site that is asleep, so a visit never reaches the cluster or wakes it.
  defp site(%{asleep: true}, host, _service, page) do
    text =
      ~s(This site is asleep. <a style="color:inherit" href="#{page}">Wake it in Pumphouse</a>)

    %{match: [%{host: [host]}], handle: [page(503, text)], terminal: true}
  end

  defp site(%{asleep: false}, host, service, _page) do
    options = %{headers: %{request: %{delete: @worker_headers}}}
    route(host, service <> ".svc.cluster.local:80", options)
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
