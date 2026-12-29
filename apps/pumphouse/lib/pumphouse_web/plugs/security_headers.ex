defmodule PumphouseWeb.Plugs.SecurityHeaders do
  @moduledoc "Allows scripts only from the app's own origin, and never lets a page be shown in a frame."
  import Plug.Conn

  @turnstile "https://challenges.cloudflare.com"

  def init(page) when page in [:app, :captcha], do: page

  def call(conn, page) do
    {script, frame, form} =
      case page do
        :app -> {"'self'", "'none'", "'self'"}
        :captcha -> {"'self' #{@turnstile}", @turnstile, "'self' https://github.com"}
      end

    policy =
      "default-src 'none'; script-src #{script}; style-src 'self'; img-src 'self'; font-src 'self'; connect-src 'self'; " <>
        "frame-src #{frame}; form-action #{form}; frame-ancestors 'none'; base-uri 'none'; object-src 'none'"

    conn
    |> put_resp_header("content-security-policy", policy)
    |> put_resp_header("x-frame-options", "DENY")
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_resp_header("referrer-policy", "same-origin")
    |> put_resp_header("cross-origin-opener-policy", "same-origin")
    |> put_resp_header("strict-transport-security", "max-age=31536000")
    |> put_resp_header("cache-control", "no-store")
  end
end
