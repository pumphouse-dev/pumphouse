defmodule PumphouseWeb.Endpoint do
  @moduledoc "The main listener. It is reached only through Cloudflare."
  use Phoenix.Endpoint, otp_app: :pumphouse
  @before_compile PumphouseWeb.Plugs.WorkerSecret

  # The prefix limits the cookie to this one hostname, so a project site cannot set or replace it.
  @session [
    store: :cookie,
    key: "__Host-pumphouse",
    signing_salt: "pumphouse session",
    same_site: "Lax",
    secure: true,
    http_only: true,
    path: "/",
    max_age: 8 * 3600
  ]

  def session_options, do: @session

  socket "/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [session: @session], compress: false],
    longpoll: false

  plug Plug.Static, at: "/", from: :pumphouse, gzip: false, only: PumphouseWeb.static_paths()
  plug Plug.Static, at: "/vendor", from: {:phoenix, "priv/static"}, only: ~w(phoenix.min.js)

  plug Plug.Static,
    at: "/vendor",
    from: {:phoenix_live_view, "priv/static"},
    only: ~w(phoenix_live_view.min.js)

  plug Plug.RequestId

  plug Plug.Parsers,
    parsers: [:urlencoded, :json],
    pass: [],
    json_decoder: JSON,
    length: 5_000_000,
    body_reader: {PumphouseWeb.Plugs.RawBody, :read, []}

  plug Plug.MethodOverride
  plug Plug.Head
  plug Plug.Session, @session
  plug PumphouseWeb.Router
end
