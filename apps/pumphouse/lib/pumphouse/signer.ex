defmodule Pumphouse.Signer do
  @moduledoc "Signs with the GitHub App's private key, which the app can never read."

  @callback sign(binary()) :: {:ok, binary()} | {:error, String.t()}

  def sign(data) when is_binary(data), do: Application.fetch_env!(:pumphouse, :signer).sign(data)
end

defmodule Pumphouse.Signer.KMS do
  @moduledoc "Asks Cloud KMS for each signature."
  @behaviour Pumphouse.Signer
  alias Pumphouse.{Config, Google}

  @impl true
  def sign(data) when is_binary(data) do
    %Config{signing_key: key} = Config.get()
    digest = Base.encode64(:crypto.hash(:sha256, data))

    case Req.post("https://cloudkms.googleapis.com/v1/#{key}:asymmetricSign",
           auth: {:bearer, Google.access_token()},
           json: %{digest: %{sha256: digest}}
         ) do
      {:ok, %{status: 200, body: %{"signature" => signature}}} -> {:ok, Base.decode64!(signature)}
      {:ok, %{status: status}} -> {:error, "Cloud KMS answered #{status}"}
      {:error, error} -> {:error, "Cloud KMS: #{Exception.message(error)}"}
    end
  end
end
