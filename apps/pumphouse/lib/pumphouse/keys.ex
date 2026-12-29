defmodule Pumphouse.Keys do
  @moduledoc "Fetches the public keys that identity tokens are signed with."

  @callback fetch(String.t()) :: {:ok, [map()]} | {:error, String.t()}

  @max_age 3600
  @min_age 30

  @doc "Finds one key. Unknown key IDs cause a new fetch, but no more than one every 30 seconds."
  def find(url, key_id) when is_binary(url) and is_binary(key_id) do
    now = System.monotonic_time(:second)

    case :persistent_term.get({__MODULE__, url}, nil) do
      {keys, fetched_at} when now - fetched_at < @max_age ->
        case Enum.find(keys, &(&1["kid"] == key_id)) do
          nil when now - fetched_at >= @min_age -> refresh(url, key_id, now)
          nil -> {:error, "unknown signing key"}
          key -> {:ok, key}
        end

      _missing_or_old ->
        refresh(url, key_id, now)
    end
  end

  defp refresh(url, key_id, now) do
    with {:ok, keys} <- Application.fetch_env!(:pumphouse, :keys).fetch(url) do
      :persistent_term.put({__MODULE__, url}, {keys, now})

      case Enum.find(keys, &(&1["kid"] == key_id)) do
        nil -> {:error, "unknown signing key"}
        key -> {:ok, key}
      end
    end
  end
end

defmodule Pumphouse.Keys.HTTP do
  @behaviour Pumphouse.Keys

  @impl true
  def fetch(url) when is_binary(url) do
    case Req.get(url, receive_timeout: 5_000) do
      {:ok, %{status: 200, body: body}} -> parse(body)
      {:ok, %{status: status}} -> {:error, "the signing keys answered #{status}"}
      {:error, error} -> {:error, "the signing keys: #{Exception.message(error)}"}
    end
  end

  # The cluster serves its keys with a content type that Req does not decode by itself.
  defp parse(%{"keys" => keys}) when is_list(keys), do: {:ok, keys}

  defp parse(body) when is_binary(body) do
    case JSON.decode(body) do
      {:ok, %{"keys" => keys}} when is_list(keys) -> {:ok, keys}
      _ -> {:error, "the signing keys were not valid"}
    end
  end

  defp parse(_body), do: {:error, "the signing keys were not valid"}
end
