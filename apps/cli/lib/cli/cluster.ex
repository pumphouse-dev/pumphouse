defmodule Cli.Cluster do
  @moduledoc "Reaches the cluster with the owner's own access."
  alias Cli.{Google, World}

  @doc "Runs kubectl with its own configuration file, so the owner's other clusters are never touched."
  def kubectl(%World{} = world, arguments, options \\ []),
    do: world.run.(["kubectl" | arguments], Keyword.put(options, :env, environment(world)))

  def environment(%World{root: root}),
    do: [{"KUBECONFIG", Path.join(root, "_build/pumphouse-kubeconfig")}]

  @doc "Answers `:none` if there is no cluster."
  def connect(%World{settings: settings} = world) do
    region = "--region=#{settings.region}"

    with {:ok, names} <-
           Google.gcloud(world, ["container", "clusters", "list", region, "--format=value(name)"]) do
      if "pumphouse" in String.split(names) do
        arguments = ["container", "clusters", "get-credentials", "pumphouse", region]
        with {:ok, _} <- Google.gcloud(world, arguments, env: environment(world)), do: :ok
      else
        :none
      end
    end
  end

  @doc "GKE adds the kind of object that mounts secrets a minute or two after it creates a cluster."
  def wait_for_secret_mounts(%World{} = world, tries) do
    kind = "customresourcedefinition/secretproviderclasses.secrets-store.csi.x-k8s.io"

    case kubectl(world, ["get", kind, "--output=name"]) do
      {:ok, _} ->
        :ok

      {:error, _} when tries > 1 ->
        world.sleep.(5_000)
        wait_for_secret_mounts(world, tries - 1)

      {:error, _} ->
        {:error, "The cluster cannot mount secrets yet. Run `make up` again in a few minutes."}
    end
  end

  def scale(%World{} = world, namespace, replicas) when is_integer(replicas) do
    arguments = [
      "scale",
      "deployment",
      "--all",
      "--namespace=#{namespace}",
      "--replicas=#{replicas}"
    ]

    case kubectl(world, arguments) do
      {:ok, _} -> :ok
      {:error, output} -> if output =~ "no objects passed", do: :ok, else: {:error, output}
    end
  end

  def project_namespaces(%World{} = world) do
    arguments = ["get", "namespaces", "--selector=managed-by=pumphouse", "--output=name"]

    with {:ok, output} <- kubectl(world, arguments),
         do: {:ok, for("namespace/" <> name <- String.split(output), do: name)}
  end

  def wait_until_ready(%World{} = world, namespace, timeout) do
    case kubectl(world, [
           "wait",
           "deployment",
           "--all",
           "--namespace=#{namespace}",
           "--for=condition=Available",
           "--timeout=#{timeout}s"
         ]) do
      {:ok, _} -> :ok
      {:error, output} -> {:error, output}
    end
  end

  def wait_until_gone(%World{} = world, namespace) do
    arguments = [
      "wait",
      "pod",
      "--all",
      "--namespace=#{namespace}",
      "--for=delete",
      "--timeout=120s"
    ]

    case kubectl(world, arguments) do
      {:ok, _} -> :ok
      {:error, output} -> if output =~ "no matching resources", do: :ok, else: {:error, output}
    end
  end
end
