defmodule Cli.Cloudflare do
  @moduledoc "The offline setting, and the one route setting that Terraform cannot make."
  alias Cli.World

  @title "pumphouse-settings"

  @doc "Reads the offline setting. `:new` means that it was never set."
  def state(%World{} = world) do
    case namespace(world) do
      {:ok, nil} ->
        {:ok, :new}

      {:ok, id} ->
        case call(
               world,
               :get,
               "/accounts/#{account(world)}/storage/kv/namespaces/#{id}/values/state"
             ) do
          {:ok, "online"} -> {:ok, :online}
          {:ok, "offline"} -> {:ok, :offline}
          {:ok, _other} -> {:error, "The offline setting holds something unexpected."}
          {:error, :not_found} -> {:ok, :new}
          {:error, reason} -> {:error, reason}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  def put_state(%World{} = world, state) when state in [:online, :offline] do
    case namespace(world) do
      {:ok, nil} ->
        {:error, "There is no installation yet. Run `make up` first."}

      {:ok, id} ->
        path = "/accounts/#{account(world)}/storage/kv/namespaces/#{id}/values/state"

        with {:ok, _} <- call(world, :put, path, body: Atom.to_string(state)),
             do: :ok

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc "Above the free plan's daily limit, requests must fail and not skip the Worker."
  def fail_closed(%World{settings: settings} = world) do
    path = "/zones/#{settings.cloudflare_zone}/workers/routes"

    with {:ok, %{"result" => routes}} <- call(world, :get, path) do
      own = Enum.filter(routes, &(&1["script"] == "pumphouse"))

      for %{"request_limit_fail_open" => open} = route when open != false <- own do
        call(world, :put, "#{path}/#{route["id"]}",
          json: %{pattern: route["pattern"], script: "pumphouse", request_limit_fail_open: false}
        )
      end

      with {:ok, %{"result" => routes}} <- call(world, :get, path) do
        own = Enum.filter(routes, &(&1["script"] == "pumphouse"))

        if length(own) == 2 and Enum.all?(own, &(&1["request_limit_fail_open"] == false)),
          do: :ok,
          else: {:error, "Cloudflare did not make the Worker's routes fail closed."}
      end
    end
  end

  defp namespace(world) do
    path = "/accounts/#{account(world)}/storage/kv/namespaces?per_page=100"

    with {:ok, %{"result" => found}} when is_list(found) <- call(world, :get, path),
         do: {:ok, Enum.find_value(found, &if(&1["title"] == @title, do: &1["id"]))}
  end

  defp account(world), do: world.settings.cloudflare_account

  defp call(world, method, path, options \\ []) do
    case world.env.("CLOUDFLARE_API_TOKEN") do
      token when token in [nil, ""] ->
        {:error, "Put your Cloudflare API token in CLOUDFLARE_API_TOKEN."}

      token ->
        request = [
          method: method,
          url: "https://api.cloudflare.com/client/v4" <> path,
          auth: {:bearer, token}
        ]

        case World.request(world, request ++ options) do
          {:ok, %{status: status, body: body}} when status in 200..299 -> {:ok, body}
          {:ok, %{status: 404}} -> {:error, :not_found}
          {:ok, %{status: status}} -> {:error, "Cloudflare answered #{status}."}
          {:error, error} -> {:error, "Cloudflare: #{Exception.message(error)}"}
        end
    end
  end
end
