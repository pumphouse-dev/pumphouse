defmodule Pumphouse.IdentityToken do
  @moduledoc """
  Checks the signed tokens that prove who a machine caller is.

  Each kind of caller has its own issuer, keys, and audience, so a token meant for one
  service or caller is refused by every other.
  """

  alias Pumphouse.{Config, Keys}

  @github "https://token.actions.githubusercontent.com"
  @google "https://accounts.google.com"
  # This is the public client ID of the gcloud command, whose tokens the owner's commands send.
  @gcloud "32555940559.apps.googleusercontent.com"
  @leeway 30

  def controller_audience, do: "pumphouse-app"

  def verify(token, :ci) when is_binary(token) do
    verify(token, @github, @github <> "/.well-known/jwks", Config.app_url(Config.get()))
  end

  def verify(token, :controller) when is_binary(token) do
    %Config{cluster_issuer: issuer} = Config.get()

    with {:ok, claims} <- verify(token, issuer, issuer <> "/jwks", controller_audience()) do
      if claims["sub"] == "system:serviceaccount:controller:controller",
        do: {:ok, claims},
        else: {:error, "the token is not the controller's"}
    end
  end

  def verify(token, :owner) when is_binary(token) do
    %Config{owner_google_account: owner} = Config.get()

    with {:ok, claims} <-
           verify(token, @google, "https://www.googleapis.com/oauth2/v3/certs", @gcloud) do
      if claims["email"] == owner and claims["email_verified"] == true,
        do: {:ok, claims},
        else: {:error, "the token is not the owner's"}
    end
  end

  defp verify(token, issuer, keys_url, audience) do
    with {:ok, key_id} <- key_id(token),
         {:ok, key} <- Keys.find(keys_url, key_id),
         {:ok, claims} <- signed_claims(token, key),
         :ok <- current(claims) do
      cond do
        claims["iss"] != issuer -> {:error, "the token has the wrong issuer"}
        audience not in List.wrap(claims["aud"]) -> {:error, "the token is for another service"}
        true -> {:ok, claims}
      end
    end
  end

  defp key_id(token) do
    with [header, _claims, _signature] <- String.split(token, "."),
         {:ok, header} <- Base.url_decode64(header, padding: false),
         {:ok, %{"alg" => "RS256", "kid" => key_id}} when is_binary(key_id) <- JSON.decode(header) do
      {:ok, key_id}
    else
      _ -> {:error, "the token is malformed"}
    end
  end

  defp signed_claims(token, key) do
    case JOSE.JWT.verify_strict(JOSE.JWK.from_map(key), ["RS256"], token) do
      {true, %JOSE.JWT{fields: claims}, _} -> {:ok, claims}
      _ -> {:error, "the token's signature is wrong"}
    end
  rescue
    _ -> {:error, "the token's signature is wrong"}
  end

  defp current(%{"exp" => expires_at} = claims) when is_integer(expires_at) do
    now = System.system_time(:second)

    cond do
      now > expires_at + @leeway ->
        {:error, "the token has expired"}

      is_integer(claims["nbf"]) and now < claims["nbf"] - @leeway ->
        {:error, "the token is not valid yet"}

      true ->
        :ok
    end
  end

  defp current(_claims), do: {:error, "the token does not expire"}
end
