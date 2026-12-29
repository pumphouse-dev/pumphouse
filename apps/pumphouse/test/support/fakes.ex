defmodule Pumphouse.Turnstile.Fake do
  @behaviour Pumphouse.Turnstile
  @impl true
  def passed?(answer, _address), do: answer == "passed"
end

defmodule Pumphouse.SignIn.Fake do
  @moduledoc "The code names the person, such as `1:owner`."
  @behaviour Pumphouse.SignIn
  @impl true
  def identify(code, _verifier) do
    case String.split(code, ":") do
      [id, username] -> {:ok, %{id: String.to_integer(id), username: username}}
      _ -> {:error, "refused"}
    end
  end
end

defmodule Pumphouse.Signer.Fake do
  @behaviour Pumphouse.Signer
  @impl true
  def sign(data), do: {:ok, :crypto.hash(:sha256, data)}
end

defmodule Pumphouse.Keys.Fake do
  @moduledoc "One real key pair signs every test token, and `issue/2` makes tokens that are valid unless told otherwise."
  @behaviour Pumphouse.Keys
  alias Pumphouse.{Config, IdentityToken}

  defp pair do
    case :persistent_term.get(__MODULE__, nil) do
      nil ->
        key = JOSE.JWK.generate_key({:rsa, 2048})
        :persistent_term.put(__MODULE__, key)
        key

      key ->
        key
    end
  end

  @impl true
  def fetch(_url) do
    {_, public} = pair() |> JOSE.JWK.to_public() |> JOSE.JWK.to_map()
    {:ok, [Map.merge(public, %{"kid" => "test", "alg" => "RS256"})]}
  end

  def issue(kind, claims \\ %{}, key \\ nil) do
    now = System.system_time(:second)
    claims = Map.merge(%{"exp" => now + 300, "iat" => now}, Map.merge(defaults(kind), claims))

    {_, token} =
      (key || pair())
      |> JOSE.JWT.sign(%{"alg" => "RS256", "kid" => "test"}, claims)
      |> JOSE.JWS.compact()

    token
  end

  defp defaults(:owner) do
    %{
      "iss" => "https://accounts.google.com",
      "aud" => "32555940559.apps.googleusercontent.com",
      "email" => Config.get().owner_google_account,
      "email_verified" => true
    }
  end

  defp defaults(:controller) do
    %{
      "iss" => Config.get().cluster_issuer,
      "aud" => [IdentityToken.controller_audience()],
      "sub" => "system:serviceaccount:controller:controller"
    }
  end

  defp defaults(:ci) do
    %{
      "iss" => "https://token.actions.githubusercontent.com",
      "aud" => Config.app_url(Config.get()),
      "job_workflow_ref" => Config.workflow_ref(Config.get()),
      "job_workflow_sha" => Config.get().accepted_workflow,
      "event_name" => "push",
      "run_id" => "77"
    }
  end
end
