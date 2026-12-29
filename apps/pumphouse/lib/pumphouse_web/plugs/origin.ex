defmodule PumphouseWeb.Plugs.Origin do
  @moduledoc "Refuses a request that would change something unless it comes from the app's own pages."
  import Plug.Conn

  def init(options), do: options

  def call(%Plug.Conn{method: method} = conn, _options) when method in ["GET", "HEAD"], do: conn

  def call(conn, _options) do
    case get_req_header(conn, "origin") do
      [origin] ->
        if origin in allowed(), do: conn, else: PumphouseWeb.Plugs.WorkerSecret.refuse(conn)

      _ ->
        PumphouseWeb.Plugs.WorkerSecret.refuse(conn)
    end
  end

  # LiveView checks its own connections against the same list.
  defp allowed, do: PumphouseWeb.Endpoint.config(:check_origin)
end
