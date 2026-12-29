defmodule Pumphouse.Projects.Starter do
  @moduledoc "The files of the starter project, which are built into the app."

  @root Path.expand("../../../../../starter", __DIR__)
  @paths @root
         |> Path.join("**")
         |> Path.wildcard(match_dot: true)
         |> Enum.reject(&File.dir?/1)
         |> Enum.sort()

  for path <- @paths, do: @external_resource(path)
  @files Map.new(@paths, &{Path.relative_to(&1, @root), File.read!(&1)})

  @workflow ".github/workflows/ci.yml"
  @version "ACCEPTED_WORKFLOW"
  def workflow_path, do: @workflow

  @doc "The files of a new project, with their Git modes."
  def files(project, organization, version)
      when is_binary(project) and is_binary(organization) and is_binary(version) do
    Map.new(@files, fn {path, text} ->
      {path,
       {"100644", text |> String.replace("PROJECT_NAME", project) |> fill(organization, version)}}
    end)
  end

  @doc "A project's workflow file at a new version. Nothing else in it changes."
  def workflow(organization, version) when is_binary(organization) and is_binary(version) do
    @files |> Map.fetch!(@workflow) |> fill(organization, version)
  end

  defp fill(text, organization, version) do
    text |> String.replace("ORGANIZATION", organization) |> String.replace(@version, version)
  end
end
