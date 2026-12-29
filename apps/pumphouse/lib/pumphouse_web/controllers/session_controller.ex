defmodule PumphouseWeb.SessionController do
  use PumphouseWeb, :controller
  alias Pumphouse.{Accounts, Config, RateLimit, Turnstile}
  alias PumphouseWeb.Plugs.WorkerSecret

  plug :limit when action in [:create, :start_github, :finish_github]

  def new(conn, _params) do
    signed_in =
      case Accounts.actor(get_session(conn, "token")) do
        {:ok, actor} -> actor
        :error -> nil
      end

    render_page(conn, 200, signed_in, nil)
  end

  @doc "Starts a viewer session once the captcha is passed."
  def create(conn, params) do
    if Turnstile.passed?(text(params["cf-turnstile-response"]), WorkerSecret.address(conn)) do
      conn |> begin(Accounts.start_viewer_session()) |> redirect(to: "/projects")
    else
      render_page(conn, 422, nil, "The captcha was not completed. Try again.")
    end
  end

  def start_github(conn, _params) do
    {url, state} = Accounts.start_sign_in()
    conn |> put_session("sign_in_state", state) |> redirect(external: url)
  end

  def finish_github(conn, params) do
    state = get_session(conn, "sign_in_state")
    conn = delete_session(conn, "sign_in_state")

    case Accounts.finish_sign_in(params["state"], state, params["code"]) do
      {:ok, session} ->
        conn |> begin(session) |> redirect(to: "/projects")

      {:error, :refused} ->
        render_page(conn, 403, nil, "The sign in could not be completed. Start again.")
    end
  end

  def delete(conn, _params) do
    end_current(conn)
    conn |> configure_session(drop: true) |> redirect(to: "/session")
  end

  # A new session replaces the old one, so the old token cannot be used again.
  defp begin(conn, {token, session}) do
    end_current(conn)

    conn
    |> configure_session(renew: true)
    |> clear_session()
    |> put_session("token", token)
    |> put_session(:live_socket_id, Accounts.socket_id(session.id))
  end

  defp end_current(conn) do
    case Accounts.actor(get_session(conn, "token")) do
      {:ok, actor} -> Accounts.end_session(actor.session)
      :error -> :ok
    end
  end

  defp render_page(conn, status, actor, error) do
    conn
    |> put_status(status)
    |> put_view(html: PumphouseWeb.SessionHTML)
    |> render(:new,
      actor: actor,
      error: error,
      site_key: Config.get().turnstile_site_key,
      page_title: "Sign in"
    )
  end

  defp limit(conn, _options) do
    if RateLimit.allow?({:sign_in, WorkerSecret.address(conn)}, 20, 300),
      do: conn,
      else:
        conn
        |> put_resp_content_type("text/plain")
        |> send_resp(429, "Too many attempts. Try again in five minutes.")
        |> halt()
  end

  defp text(value) when is_binary(value), do: value
  defp text(_value), do: ""
end
