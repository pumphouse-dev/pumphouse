defmodule PumphouseWeb.Plugs.HumanSession do
  @moduledoc "Requires a human session, and limits how fast each one can make requests."
  import Plug.Conn
  import Phoenix.Controller, only: [redirect: 2]
  alias Pumphouse.{Accounts, RateLimit}
  alias PumphouseWeb.Plugs.WorkerSecret

  def init(options), do: options

  def call(conn, _options) do
    with {:ok, actor} <- Accounts.actor(get_session(conn, "token")),
         true <-
           RateLimit.allow?({:page, actor.session.id}, 300, 60) and
             RateLimit.allow?({:page, WorkerSecret.address(conn)}, 600, 60) do
      assign(conn, :actor, actor)
    else
      :error ->
        conn |> redirect(to: "/session") |> halt()

      false ->
        conn
        |> put_resp_content_type("text/plain")
        |> send_resp(429, "Too many requests. Try again in a minute.")
        |> halt()
    end
  end
end
