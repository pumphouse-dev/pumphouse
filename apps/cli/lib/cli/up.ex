defmodule Cli.Up do
  @moduledoc "Creates the installation, or applies changes to it."
  alias Cli.{App, Cloudflare, Cluster, Google, Images, Terraform, World}

  def run(%World{} = world) do
    # Nothing may change before this is known, or an installation that is offline could come back by accident.
    case Cloudflare.state(world) do
      {:ok, :offline} ->
        {:error, "Pumphouse is offline, so nothing was changed. Run `make online` first."}

      {:error, reason} ->
        {:error, "The offline setting could not be read, so nothing was changed. #{reason}"}

      {:ok, state} when state in [:new, :online] ->
        with :ok <- install(world), do: finish(world, state)
    end
  end

  defp install(world) do
    with :ok <- Google.enable_services(world),
         {:ok, billing} <- Google.billing_account(world),
         :ok <- Google.state_bucket(world),
         {:ok, _} <- build_worker(world),
         {:ok, _} <-
           Terraform.apply(world, "edge", %{
             worker_script: Path.join(world.root, "worker/dist/worker.js")
           }),
         :ok <- Cloudflare.fail_closed(world),
         {:ok, data} <-
           Terraform.apply(world, "data", %{
             state_bucket: Google.bucket(world),
             billing_account: billing
           }),
         :ok <- Google.owner_secrets(world),
         {:ok, signing_key} <- Google.signing_key(world, data["signing_key"], data["key_ring"]),
         {:ok, images} <-
           Images.build(
             world,
             data["image_repository"],
             data["build_account"],
             data["build_bucket"]
           ) do
      platform(world, %{
        state_bucket: Google.bucket(world),
        signing_key: signing_key,
        images: images
      })
    end
  end

  # Terraform cannot plan objects of a kind that the cluster adds until there is a cluster.
  defp platform(world, variables) do
    with :ok <- cluster(world, variables),
         :ok <- Cluster.wait_for_secret_mounts(world, 120),
         {:ok, _} <- Terraform.apply(world, "platform", variables),
         do: Cluster.connect(world)
  end

  defp cluster(world, variables) do
    with :none <- Cluster.connect(world),
         {:ok, _} <-
           Terraform.apply(world, "platform", variables, only: ["google_container_cluster.main"]),
         do: Cluster.connect(world)
  end

  defp build_worker(world) do
    folder = Path.join(world.root, "worker")

    with {:ok, _} <- world.run.(["npm", "ci", "--no-audit", "--no-fund"], cd: folder),
         do: world.run.(["npm", "run", "build"], cd: folder)
  end

  defp finish(world, state) do
    with {:ok, _} <- App.wait_until_healthy(world, 60) do
      if state == :new do
        with :ok <- Cloudflare.put_state(world, :online), do: done(world)
      else
        done(world)
      end
    end
  end

  defp done(world) do
    world.say.("Pumphouse is up at https://app.#{world.settings.domain}.")
    :ok
  end
end
