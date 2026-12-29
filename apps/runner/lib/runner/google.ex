defmodule Runner.Google do
  @moduledoc "Reads the one secret that a runner may read."

  @token_url "http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token"

  def secret(project, name) do
    %{status: 200, body: %{"access_token" => token}} =
      Req.get!(@token_url,
        headers: [{"metadata-flavor", "Google"}],
        retry: :transient,
        max_retries: 8
      )

    url =
      "https://secretmanager.googleapis.com/v1/projects/#{project}/secrets/#{name}/versions/latest:access"

    %{status: 200, body: %{"payload" => %{"data" => data}}} =
      Req.get!(url, auth: {:bearer, token}, retry: :transient, max_retries: 5)

    data |> Base.decode64!() |> String.trim()
  end
end
