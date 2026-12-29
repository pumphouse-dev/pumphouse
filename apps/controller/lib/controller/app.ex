defmodule Controller.App do
  @moduledoc "Asks the app what should be running, and tells it what is."
  alias Controller.Config
  alias Protocol.{ClusterReport, ClusterState, Codec, RunTokens}

  def desired(%Config{} = config) do
    with {:ok, body} <- call(config, :get, nil), do: Codec.decode(ClusterState, body)
  end

  def report(%Config{} = config, %ClusterReport{} = report) do
    with {:ok, body} <- call(config, :patch, Codec.encode(report)),
         do: Codec.decode(RunTokens, body)
  end

  defp call(config, method, body) do
    options = [
      method: method,
      url: config.app_url <> "/api/cluster-state",
      auth: {:bearer, config.app_token_file |> File.read!() |> String.trim()},
      retry: false,
      receive_timeout: 20_000
    ]

    case Req.request(if body, do: options ++ [json: body], else: options) do
      {:ok, %{status: 200, body: body}} -> {:ok, body}
      {:ok, %{status: status}} -> {:error, "the app answered #{status}"}
      {:error, error} -> {:error, "the app: #{Exception.message(error)}"}
    end
  end
end
