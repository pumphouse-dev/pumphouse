defmodule PumphouseWeb.Api do
  @moduledoc "Turns request bodies into messages, and messages into responses."
  import Plug.Conn
  alias Protocol.Codec

  @doc "Decodes the body as one message. Path parameters are not part of it."
  def decode(conn, module) when is_atom(module), do: Codec.decode(module, conn.body_params)

  def message(conn, status \\ 200, %_module{} = message),
    do: respond(conn, status, Codec.encode(message))

  def error(conn, status, reason) when is_binary(reason),
    do: respond(conn, status, %{error: reason})

  defp respond(conn, status, data) do
    conn |> put_resp_content_type("application/json") |> send_resp(status, JSON.encode!(data))
  end
end
