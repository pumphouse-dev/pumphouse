defmodule PumphouseWeb.Layouts do
  use PumphouseWeb, :component

  def root(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="csrf-token" content={Plug.CSRFProtection.get_csrf_token()} />
        <meta name="color-scheme" content="dark" />
        <.live_title suffix=" · Pumphouse">{assigns[:page_title] || "Projects"}</.live_title>
        <meta property="og:type" content="website" />
        <meta property="og:site_name" content="Pumphouse" />
        <meta property="og:title" content="Pumphouse" />
        <meta
          property="og:description"
          content="Pumphouse is a collaborative, hosted, agentic development environment for web projects."
        />
        <meta property="og:image" content={url(~p"/og.png")} />
        <meta name="twitter:card" content="summary_large_image" />
        <link rel="icon" href="/favicon.svg" type="image/svg+xml" />
        <link rel="apple-touch-icon" href="/apple-touch-icon.png" />
        <link rel="stylesheet" href="/assets/app.css" />
        <script defer src="/vendor/phoenix.min.js">
        </script>
        <script defer src="/vendor/phoenix_live_view.min.js">
        </script>
        <script defer src="/assets/app.js">
        </script>
      </head>
      <body>{@inner_content}</body>
    </html>
    """
  end
end
