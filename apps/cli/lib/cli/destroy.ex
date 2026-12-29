defmodule Cli.Destroy do
  @moduledoc "Deletes one project through the app, which has to be running."
  alias Cli.{App, Cloudflare, Cluster, World}

  def run(%World{} = world, name) when is_binary(name) do
    with :ok <- online(world),
         :ok <- connect(world),
         {:ok, installation} <- running(world),
         {:project, %{}} <- {:project, find(installation, name)},
         {:name, ^name} <- {:name, confirm(world, name)},
         :ok <- App.delete_project(world, name) do
      wait(world, name, nil, 360)
    else
      {:project, nil} -> {:error, "There is no project named #{name}. Nothing was changed."}
      {:name, _} -> {:error, "The names do not match. Nothing was changed."}
      {:error, reason} -> {:error, reason}
    end
  end

  defp online(world) do
    case Cloudflare.state(world) do
      {:ok, :online} ->
        :ok

      {:ok, _} ->
        {:error, "Pumphouse is offline, so nothing was changed. Run `make online` first."}

      {:error, reason} ->
        {:error, "Nothing was changed. #{reason}"}
    end
  end

  defp connect(world) do
    case Cluster.connect(world) do
      :ok -> :ok
      :none -> {:error, "There is no cluster. Nothing was changed."}
      {:error, reason} -> {:error, "Nothing was changed. #{reason}"}
    end
  end

  defp running(world) do
    with {:error, reason} <- App.describe(world) do
      {:error,
       "The app did not respond, so nothing was changed. Run `make online` first. #{reason}"}
    end
  end

  defp find(installation, name), do: Enum.find(installation.projects, &(&1.name == name))

  defp confirm(world, name) do
    world.say.(
      "This deletes #{name} for good: its GitHub repo with its code, issues, and pull requests, its sites, its images, and its history here."
    )

    world.ask.("Type the project's name to confirm: ")
  end

  defp wait(_world, name, error, 0),
    do: {:error, "#{name} is still being deleted, and Pumphouse keeps trying. #{error}"}

  defp wait(world, name, last_error, checks) do
    case App.describe(world) do
      {:ok, installation} ->
        case find(installation, name) do
          nil ->
            world.say.("#{name} is deleted.")
            :ok

          %{error: error} ->
            if error && error != last_error, do: world.say.("Still trying: #{error}")
            world.sleep.(5_000)
            wait(world, name, error, checks - 1)
        end

      {:error, _reason} ->
        world.sleep.(5_000)
        wait(world, name, last_error, checks - 1)
    end
  end
end
