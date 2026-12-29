defmodule PumphouseWeb.Plugs.Machine do
  @moduledoc "Requires proof of one kind of machine identity. No machine can approve a gate."
  import Plug.Conn
  alias Pumphouse.{IdentityToken, RateLimit, Runs, Webhooks}
  alias Pumphouse.Changes.Change
  alias PumphouseWeb.Plugs.WorkerSecret

  @kinds [:ci, :controller, :owner, :runner, :github]
  def init(kind) when kind in @kinds, do: kind

  def call(conn, kind) do
    if kind in [:ci, :github] and
         not RateLimit.allow?({kind, WorkerSecret.address(conn)}, 300, 60) do
      refuse(conn, 429, "too many requests")
    else
      check(conn, kind)
    end
  end

  defp check(conn, :github) do
    if Webhooks.signed?(
         IO.iodata_to_binary(conn.assigns[:raw_body] || ""),
         List.first(get_req_header(conn, "x-hub-signature-256"))
       ),
       do: assign(conn, :machine, :github),
       else: refuse(conn, 401, "the signature is wrong")
  end

  defp check(conn, :runner) do
    # The token must belong to the exact run that the URL names.
    with {:ok, token} <- bearer(conn),
         {:ok, run} <- Runs.authenticate(token),
         %{"project" => project, "change" => change, "run" => id} <- conn.path_params,
         true <-
           {project, change, id} ==
             {run.project.name, Change.label(run.change), Integer.to_string(run.id)} do
      conn |> assign(:machine, :runner) |> assign(:run, run)
    else
      _ -> refuse(conn, 401, "the run token is not valid")
    end
  end

  defp check(conn, kind) when kind in [:ci, :controller, :owner] do
    with {:ok, token} <- bearer(conn),
         {:ok, claims} <- IdentityToken.verify(token, kind) do
      conn |> assign(:machine, kind) |> assign(:claims, claims)
    else
      :error -> refuse(conn, 401, "an identity token is required")
      {:error, reason} -> refuse(conn, 401, reason)
    end
  end

  defp bearer(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> token] when byte_size(token) <= 10_000 -> {:ok, token}
      _ -> :error
    end
  end

  defp refuse(conn, status, reason) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, JSON.encode!(%{error: reason}))
    |> halt()
  end
end
