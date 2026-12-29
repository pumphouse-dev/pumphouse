defmodule Pumphouse.SignIn do
  @moduledoc "Learns who someone is from GitHub. Their token is used once and never leaves this module."

  @callback identify(String.t(), String.t()) ::
              {:ok, %{id: integer(), username: String.t()}} | {:error, String.t()}

  def identify(code, verifier) when is_binary(code) and is_binary(verifier) do
    Application.fetch_env!(:pumphouse, :sign_in).identify(code, verifier)
  end
end

defmodule Pumphouse.SignIn.GitHub do
  @behaviour Pumphouse.SignIn
  alias Pumphouse.Config

  @impl true
  def identify(code, verifier) do
    config = Config.get()

    form = [
      client_id: config.oauth_client_id,
      client_secret: config.oauth_client_secret,
      code: code,
      code_verifier: verifier,
      redirect_uri: Config.app_url(config) <> "/session/github"
    ]

    with {:ok, %{status: 200, body: %{"access_token" => token}}} <-
           request(:post, "https://github.com/login/oauth/access_token",
             form: form,
             headers: [accept: "application/json"]
           ),
         {:ok, %{status: 200, body: %{"id" => id, "login" => username}}}
         when is_integer(id) and is_binary(username) <-
           request(:get, "https://api.github.com/user", auth: {:bearer, token}) do
      {:ok, %{id: id, username: username}}
    else
      # The answer can hold a token, so it is not described here.
      _ -> {:error, "GitHub did not confirm the sign in"}
    end
  end

  defp request(method, url, options) do
    [method: method, url: url, receive_timeout: 10_000]
    |> Keyword.merge(options)
    |> Keyword.merge(Application.get_env(:pumphouse, :sign_in_request, []))
    |> Req.request()
  end
end
