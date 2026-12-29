defmodule PumphouseWeb.Plugs.RawBody do
  @moduledoc "Keeps the exact body of a webhook, because GitHub signs those bytes."

  def read(%Plug.Conn{request_path: "/api/github-events"} = conn, options) do
    case Plug.Conn.read_body(conn, options) do
      {result, body, conn} when result in [:ok, :more] ->
        {result, body, Plug.Conn.assign(conn, :raw_body, [conn.assigns[:raw_body] || "" | body])}

      error ->
        error
    end
  end

  def read(conn, options), do: Plug.Conn.read_body(conn, options)
end
