defmodule Pumphouse.Google do
  @moduledoc "Signs in to Google APIs as the app's own identity, through the cluster's metadata server."

  @token_url "http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token"

  def access_token do
    case :persistent_term.get(__MODULE__, nil) do
      {token, expires_at} when is_binary(token) and is_integer(expires_at) ->
        if System.system_time(:second) < expires_at - 120, do: token, else: fetch()

      nil ->
        fetch()
    end
  end

  def secret(project, name) when is_binary(project) and is_binary(name) do
    url =
      "https://secretmanager.googleapis.com/v1/projects/#{project}/secrets/#{name}/versions/latest:access"

    %{status: 200, body: %{"payload" => %{"data" => data}}} =
      Req.get!(url, auth: {:bearer, access_token()})

    Base.decode64!(data)
  end

  defp fetch do
    # Workload identity can take a few seconds to answer after a pod starts.
    %{status: 200, body: %{"access_token" => token, "expires_in" => seconds}} =
      Req.get!(@token_url,
        headers: [{"metadata-flavor", "Google"}],
        retry: :transient,
        max_retries: 8
      )

    :persistent_term.put(__MODULE__, {token, System.system_time(:second) + seconds})
    token
  end
end
