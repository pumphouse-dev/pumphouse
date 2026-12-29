defmodule Pumphouse.Secrets do
  @moduledoc "Reads the app's secrets from Secret Manager when it starts. They are kept only in memory."
  alias Pumphouse.Google

  @names [worker_secret: "worker-secret", webhook_secret: "github-webhook-secret"] ++
           [
             oauth_client_secret: "github-oauth-client-secret",
             turnstile_secret: "turnstile-secret"
           ]

  def load do
    config = Application.fetch_env!(:pumphouse, Pumphouse.Config)
    project = Keyword.fetch!(config, :google_project)
    secrets = for {key, name} <- @names, do: {key, Google.secret(project, name)}
    Application.put_env(:pumphouse, Pumphouse.Config, Keyword.merge(config, secrets))

    key = Google.secret(project, "session-signing-key")

    for endpoint <- [PumphouseWeb.Endpoint, PumphouseWeb.InternalEndpoint] do
      Application.put_env(
        :pumphouse,
        endpoint,
        Keyword.put(Application.fetch_env!(:pumphouse, endpoint), :secret_key_base, key)
      )
    end

    :ok
  end
end
