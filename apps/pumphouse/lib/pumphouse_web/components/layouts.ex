defmodule PumphouseWeb.Layouts do
  use PumphouseWeb, :component

  @static Path.expand("../../../priv/static", __DIR__)
  @files %{
    "/favicon.svg" => Path.join(@static, "favicon.svg"),
    "/apple-touch-icon.png" => Path.join(@static, "apple-touch-icon.png"),
    "/og.png" => Path.join(@static, "og.png"),
    "/assets/app.css" => Path.join(@static, "assets/app.css"),
    "/assets/app.js" => Path.join(@static, "assets/app.js"),
    "/vendor/phoenix.min.js" => Application.app_dir(:phoenix, "priv/static/phoenix.min.js"),
    "/vendor/phoenix_live_view.min.js" =>
      Application.app_dir(:phoenix_live_view, "priv/static/phoenix_live_view.min.js")
  }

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
        <meta
          property="og:image"
          content={PumphouseWeb.Endpoint.static_url() <> versioned("/og.png")}
        />
        <meta name="twitter:card" content="summary_large_image" />
        <link rel="icon" href={versioned("/favicon.svg")} type="image/svg+xml" />
        <link rel="apple-touch-icon" href={versioned("/apple-touch-icon.png")} />
        <link rel="stylesheet" href={versioned("/assets/app.css")} />
        <script defer src={versioned("/vendor/phoenix.min.js")}>
        </script>
        <script defer src={versioned("/vendor/phoenix_live_view.min.js")}>
        </script>
        <script defer src={versioned("/assets/app.js")}>
        </script>
      </head>
      <body>{@inner_content}</body>
    </html>
    """
  end

  # Cloudflare and browsers keep these files for hours, so a changed file needs a new address.
  for {path, file} <- @files do
    @external_resource file
    hash = :crypto.hash(:sha256, File.read!(file)) |> Base.encode16(case: :lower)
    defp versioned(unquote(path)), do: unquote("#{path}?v=#{binary_part(hash, 0, 16)}")
  end
end
