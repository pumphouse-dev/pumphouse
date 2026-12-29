defmodule PumphouseWeb.Plugs.WorkerSecret do
  @moduledoc """
  Refuses every request that did not come through the Worker, before anything else looks at it.
  It wraps the endpoint, because Phoenix answers LiveView connections before the endpoint's plugs run.
  """
  import Plug.Conn
  alias Pumphouse.{Config, Secret}

  defmacro __before_compile__(_env) do
    quote do
      defoverridable call: 2

      def call(conn, options) do
        if PumphouseWeb.Plugs.WorkerSecret.present?(conn),
          do: super(conn, options),
          else: PumphouseWeb.Plugs.WorkerSecret.refuse(conn)
      end
    end
  end

  def present?(conn) do
    case get_req_header(conn, "x-pumphouse-worker") do
      [secret] -> Secret.equal?(secret, Config.get().worker_secret)
      _ -> false
    end
  end

  def refuse(conn),
    do: conn |> put_resp_content_type("text/plain") |> send_resp(403, "Forbidden") |> halt()

  @doc "The visitor's address, which the Worker reports."
  def address(conn) do
    case get_req_header(conn, "x-pumphouse-address") do
      [address] when byte_size(address) <= 64 -> address
      _ -> "unknown"
    end
  end
end
