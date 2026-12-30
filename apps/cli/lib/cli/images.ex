defmodule Cli.Images do
  @moduledoc "Builds Pumphouse's own images in Cloud Build. Each is named after what goes into it, so nothing is built twice."
  alias Cli.{Google, World}

  @elixir [
    "mix.exs",
    "mix.lock",
    "config",
    "apps/protocol",
    "images/cloudbuild.yaml",
    ".gcloudignore"
  ]
  @images %{
    app:
      @elixir ++
        ["apps/pumphouse", "starter", "images/app", "images/sandbox/dependency_files.yaml"],
    controller: @elixir ++ ["apps/controller", "images/controller"],
    runner: @elixir ++ ["apps/runner", "images/runner"],
    sandbox: @elixir ++ ["apps/command_server", "images/sandbox"],
    proxy: ["images/proxy", "images/cloudbuild.yaml"]
  }

  @doc "Answers with the exact image of each program, after building those that are missing."
  def build(%World{} = world, repository, account, bucket) do
    results =
      @images
      |> Task.async_stream(
        fn {name, paths} -> {name, image(world, name, paths, repository, account, bucket)} end,
        timeout: :infinity
      )
      |> Enum.map(fn {:ok, result} -> result end)

    case Enum.find(results, &match?({_, {:error, _}}, &1)) do
      {name, {:error, reason}} -> {:error, "The #{name} image could not be built.\n#{reason}"}
      nil -> {:ok, Map.new(results, fn {name, {:ok, image}} -> {name, image} end)}
    end
  end

  defp image(world, name, paths, repository, account, bucket) do
    with {:ok, version} <- version(world, paths) do
      tagged = "#{repository}/#{name}:#{version}"

      with {:error, _missing} <- digest(world, tagged),
           world.say.("Building the #{name} image."),
           {:ok, _} <- submit(world, name, tagged, account, bucket),
           do: digest(world, tagged)
    end
  end

  defp digest(world, tagged) do
    arguments = ["artifacts", "docker", "images", "describe", tagged]
    format = "--format=value(image_summary.digest)"

    with {:ok, output} <- Google.gcloud(world, arguments ++ [format]) do
      case Regex.run(~r/sha256:[0-9a-f]{64}/, output) do
        [digest] -> {:ok, String.replace(tagged, ~r/:[^:]+\z/, "@" <> digest)}
        nil -> {:error, "Artifact Registry gave no digest."}
      end
    end
  end

  # On a new installation, the permission to build can take a few minutes to apply.
  defp submit(world, name, tagged, account, bucket, tries \\ 10) do
    case submit_once(world, name, tagged, account, bucket) do
      {:error, reason} when tries > 1 ->
        if reason =~ "does not have" or reason =~ "PERMISSION_DENIED" do
          world.sleep.(20_000)
          submit(world, name, tagged, account, bucket, tries - 1)
        else
          {:error, reason}
        end

      result ->
        result
    end
  end

  defp submit_once(world, name, tagged, account, bucket) do
    Google.gcloud(
      world,
      [
        "builds",
        "submit",
        ".",
        "--config=images/cloudbuild.yaml",
        "--region=#{world.settings.region}",
        "--service-account=#{account}",
        "--gcs-source-staging-dir=gs://#{bucket}/source",
        "--gcs-log-dir=gs://#{bucket}/logs",
        "--substitutions=_NAME=#{name},_IMAGE=#{tagged}"
      ],
      cd: world.root
    )
  end

  defp version(world, paths) do
    command = ["git", "ls-files", "--cached", "--others", "--exclude-standard", "--"] ++ paths

    with {:ok, output} <- world.run.(command, cd: world.root) do
      hash =
        for path <- output |> String.split("\n", trim: true) |> Enum.uniq() |> Enum.sort(),
            not String.contains?(path, "/test/"),
            {:ok, contents} <- [File.read(Path.join(world.root, path))],
            reduce: :crypto.hash_init(:sha256) do
          state -> :crypto.hash_update(state, [path, 0, :crypto.hash(:sha256, contents)])
        end

      {:ok, hash |> :crypto.hash_final() |> Base.encode16(case: :lower) |> binary_part(0, 16)}
    end
  end
end
