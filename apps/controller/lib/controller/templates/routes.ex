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
    sites = Enum.flat_map(projects, &if(&1.deleting, do: [], else: sites(&1, domain)))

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
                [app | Enum.map(sites, &site/1)] ++
                  [%{handle: [page(404, "There is no site here.")]}],
              errors: %{
                routes:
                  Enum.map(sites, &unreachable/1) ++
                    [%{handle: [page(503, "This is starting or is not healthy.")]}]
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
        {preview, "#{project.name}--#{preview.change}.#{domain}",
         "#{Project.preview_name(preview.change)}.#{Project.namespace(project.name, :preview)}",
         "#{own}/changes/#{preview.change}/preview"}
      end

    others =
      for {kind, site, host} <- [
            {:staging, project.staging, "#{project.name}--staging.#{domain}"},
            {:production, project.production, "#{project.name}.#{domain}"}
          ],
          site != nil do
        service = "#{Project.site_name()}.#{Project.namespace(project.name, kind)}"
        {site, host, service, "#{own}/environments/#{kind}"}
      end

    previews ++ others
  end

  # The router answers for a site that is asleep, so a visit never reaches the cluster or wakes it.
  defp site({%{asleep: true}, host, _service, page}),
    do: notice(host, "This site is asleep.", page, "Wake it in Pumphouse")

  defp site({%{asleep: false}, host, service, _page}) do
    options = %{headers: %{request: %{delete: @worker_headers}}}
    route(host, service <> ".svc.cluster.local:80", options)
  end

  # The router can take a minute to read a new table, so a site can fall asleep or wake up before
  # its route says so.
  defp unreachable({_site, host, _service, page}),
    do:
      notice(host, "This site is asleep, starting, or not healthy.", page, "See it in Pumphouse")

  # Cloudflare shows its own page in place of one with status 502.
  defp notice(host, text, page, link) do
    text = ~s(#{text} <a style="color:inherit" href="#{page}">#{link}</a>)
    %{match: [%{host: [host]}], handle: [page(503, text)], terminal: true}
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
