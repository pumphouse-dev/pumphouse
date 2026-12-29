defmodule Pumphouse.Turnstile do
  @moduledoc "Asks Cloudflare whether a visitor passed the captcha."

  @callback passed?(String.t(), String.t()) :: boolean()

  def passed?(answer, address) when is_binary(answer) and is_binary(address) do
    byte_size(answer) in 1..2048 and
      Application.fetch_env!(:pumphouse, :turnstile).passed?(answer, address)
  end
end

defmodule Pumphouse.Turnstile.Cloudflare do
  @behaviour Pumphouse.Turnstile
  alias Pumphouse.Config

  @impl true
  def passed?(answer, address) do
    config = Config.get()
    host = Config.app_host(config)

    case Req.post("https://challenges.cloudflare.com/turnstile/v0/siteverify",
           form: [secret: config.turnstile_secret, response: answer, remoteip: address],
           receive_timeout: 5_000
         ) do
      {:ok, %{status: 200, body: %{"success" => true, "hostname" => ^host}}} -> true
      _ -> false
    end
  end
end
