defmodule Cli.App do
  @moduledoc "Talks to the app's internal listener through the cluster's API, as the owner."
  alias Cli.{Cluster, World}
  alias Protocol.{Codec, Installation, InstallationUpdate}

  def describe(%World{} = world),
    do:
      with(
        {:ok, body} <- call(world, :get, "/api/installation"),
        do: Codec.decode(Installation, body)
      )

  def stop_runs(%World{} = world), do: update(world, :going_offline)

  @doc "Has the app count whatever had not finished before it went offline as failed."
  def come_back(%World{} = world), do: update(world, :coming_back)

  defp update(world, state) do
    body = Codec.encode(%InstallationUpdate{state: state})

    with {:ok, body} <- call(world, :patch, "/api/installation", body),
         do: Codec.decode(Installation, body)
  end

  def delete_project(%World{} = world, name) when is_binary(name) do
    with {:ok, _} <- call(world, :delete, "/api/projects/#{name}", %{confirm: name}), do: :ok
  end

  @doc "Asks until the app answers that it is healthy."
  def wait_until_healthy(%World{} = world, tries) do
    case describe(world) do
      {:ok, %Installation{healthy: true} = installation} ->
        {:ok, installation}

      _ when tries > 1 ->
        world.sleep.(5_000)
        wait_until_healthy(world, tries - 1)

      {:error, reason} ->
        {:error, "The app is not healthy. #{reason}"}

      {:ok, _} ->
        {:error, "The app is not healthy."}
    end
  end

  defp call(world, method, path, body \\ nil) do
    with {:ok, token} <- world.run.(["gcloud", "auth", "print-identity-token"], errors: false),
         {:ok, url, close} <- world.forward.(world) do
      options = [
        method: method,
        url: url <> path,
        auth: {:bearer, token},
        receive_timeout: 20_000
      ]

      result = World.request(world, if(body, do: options ++ [json: body], else: options))
      close.()

      case result do
        {:ok, %{status: status, body: body}} when status in 200..299 -> {:ok, body}
        {:ok, %{body: %{"error" => reason}}} -> {:error, reason}
        {:ok, %{status: status}} -> {:error, "The app answered #{status}."}
        {:error, _} -> {:error, "The app did not answer."}
      end
    end
  end

  @doc "Opens a tunnel to the app through the cluster's API."
  def forward(%World{} = world) do
    environment = for {name, value} <- Cluster.environment(world), do: {~c"#{name}", ~c"#{value}"}

    port =
      Port.open({:spawn_executable, System.find_executable("kubectl")}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: ["port-forward", "--namespace=app", "deployment/app", ":4001"],
        env: environment
      ])

    # There is nothing to close if the tunnel ended before its process ID was read.
    close =
      case Port.info(port, :os_pid) do
        {:os_pid, pid} -> fn -> System.cmd("kill", ["#{pid}"], stderr_to_stdout: true) end
        nil -> fn -> :ok end
      end

    case listen(port, "") do
      {:ok, local} ->
        {:ok, "http://127.0.0.1:#{local}", close}

      :error ->
        close.()
        {:error, "The app has no running pod."}
    end
  end

  defp listen(port, seen) do
    receive do
      {^port, {:data, data}} ->
        seen = seen <> data

        case Regex.run(~r/127\.0\.0\.1:(\d+) ->/, seen) do
          [_, local] -> {:ok, local}
          nil -> listen(port, seen)
        end

      {^port, {:exit_status, _}} ->
        :error
    after
      20_000 -> :error
    end
  end
end
