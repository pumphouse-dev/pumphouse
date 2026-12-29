defmodule Spike.CommandServer do
  use Plug.Router

  plug(:match)
  plug(:dispatch)

  get("/health", do: send_resp(conn, 200, "ok"))

  post "/commands" do
    {:ok, command, conn} = read_body(conn)
    {output, status} = System.cmd("timeout", ["60", "bash", "-c", command], stderr_to_stdout: true)
    body = JSON.encode!(%{status: status, output: output |> String.replace_invalid() |> String.slice(0, 20_000)})
    send_resp(conn, 200, body)
  end

  match(_, do: send_resp(conn, 404, ""))
end

defmodule Spike.CommandServer.Closed do
  import Plug.Conn
  def init(options), do: options
  def call(conn, _options), do: send_resp(conn, 200, "runner")
end
