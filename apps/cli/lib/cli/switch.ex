defmodule Cli.Switch do
  @moduledoc "Takes the whole installation offline and brings it back."
  alias Cli.{App, Cloudflare, Cluster, Google, World}
  alias Protocol.Installation

  # Cloudflare can take this long to show a new setting everywhere.
  @spread 75_000
  @run_checks 24
  @own ["edge", "app", "egress"]

  @doc "The page goes up first. Nothing after that depends on the app being able to answer."
  def offline(%World{} = world) do
    with :ok <- Cloudflare.put_state(world, :offline) do
      world.say.("The offline page is going up. Waiting for it to reach every location.")
      world.sleep.(@spread)

      case Cluster.connect(world) do
        :ok -> stop(world)
        :none -> {:error, "The offline page is up, but there is no cluster to stop."}
        {:error, reason} -> {:error, "The offline page is up, but nothing was stopped. #{reason}"}
      end
    end
  end

  defp stop(world) do
    stop_runs(world)

    # The controller goes first, because it would bring sites and runs back.
    with :ok <- Cluster.scale(world, "controller", 0),
         :ok <- Cluster.wait_until_gone(world, "controller"),
         {:ok, projects} <- Cluster.project_namespaces(world),
         :ok <- Google.each(@own ++ projects, &Cluster.scale(world, &1, 0)),
         {:ok, _} <- Cluster.kubectl(world, ["delete", "pods", "--all", "--namespace=runs"]) do
      world.say.("Pumphouse is offline. `make online` brings it back.")
      :ok
    else
      {:error, reason} ->
        {:error, "The offline page is up, but something is still running. #{reason}"}
    end
  end

  defp stop_runs(world) do
    case App.stop_runs(world) do
      {:ok, %Installation{active_runs: active}} ->
        if active > 0, do: wait_for_runs(world, @run_checks)

      {:error, reason} ->
        world.say.("Runs could not be stopped cleanly, and will count as interrupted. #{reason}")
    end
  end

  defp wait_for_runs(world, 0),
    do: world.say.("Some runs did not stop in time, and will count as interrupted.")

  defp wait_for_runs(world, checks) do
    case App.describe(world) do
      {:ok, %Installation{active_runs: 0}} ->
        :ok

      _ ->
        world.sleep.(5_000)
        wait_for_runs(world, checks - 1)
    end
  end

  @doc "The page comes down last, and only if the app is healthy, unless the owner forces it."
  def online(%World{} = world, force?) when is_boolean(force?) do
    case Cluster.connect(world) do
      :ok ->
        case start(world) do
          {:ok, installation} ->
            report(world, installation)
            take_page_down(world)

          {:error, reason} when force? ->
            world.say.("Not healthy: #{reason}")
            Cluster.scale(world, "controller", 1)
            take_page_down(world)

          {:error, reason} ->
            {:error,
             "The offline page is still up. #{reason}\nRun `make online FORCE=1` to remove it anyway."}
        end

      :none ->
        without_cluster(
          world,
          force?,
          "There is no cluster. Run `make online FORCE=1`, and then `make up`."
        )

      {:error, reason} ->
        without_cluster(world, force?, "The cluster could not be reached. #{reason}")
    end
  end

  defp without_cluster(world, true, _reason), do: take_page_down(world)
  defp without_cluster(_world, false, reason), do: {:error, reason}

  defp start(world) do
    # The app must be there before the controller asks it what to run.
    with :ok <- Google.each(["app", "egress", "edge"], &Cluster.scale(world, &1, 1)),
         :ok <- Google.each(["app", "egress", "edge"], &Cluster.wait_until_ready(world, &1, 600)),
         {:ok, _} <- App.wait_until_healthy(world, 24),
         :ok <- Cluster.scale(world, "controller", 1),
         :ok <- Cluster.wait_until_ready(world, "controller", 600) do
      previews(world, 60)
    end
  end

  # An unhealthy preview is one change's problem, so it is reported and does not hold up the rest.
  defp previews(world, checks) do
    # The controller needs a moment to report, and until then the app only knows how things were before.
    world.sleep.(10_000)

    case App.describe(world) do
      {:ok, installation} ->
        if checks > 1 and Enum.any?(installation.projects, &(&1.unhealthy_previews != [])),
          do: previews(world, checks - 1),
          else: {:ok, installation}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp report(world, %Installation{projects: projects}) do
    for project <- projects, project.unhealthy_previews != [] do
      changes = Enum.join(project.unhealthy_previews, ", ")
      world.say.("These previews of #{project.name} are not healthy yet: #{changes}.")
    end
  end

  defp take_page_down(world) do
    with :ok <- Cloudflare.put_state(world, :online) do
      world.say.(
        "Pumphouse is online at https://app.#{world.settings.domain}. It can take a minute to appear."
      )

      :ok
    end
  end
end
