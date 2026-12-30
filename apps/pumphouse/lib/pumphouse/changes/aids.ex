defmodule Pumphouse.Changes.Aids do
  @moduledoc """
  Points a reviewer to the files of a change that need the closest look. The reviewing agent
  is told none of this.
  """
  alias Pumphouse.Changes.{Change, ChangeFile}

  # The names are part of this installation, so a project cannot change them.
  @names Path.expand("../../../../../images/sandbox/dependency_files.yaml", __DIR__)
  @external_resource @names
  {:ok, _} = Application.ensure_all_started(:yaml_elixir)

  @dependencies for {_language, kinds} <- YamlElixir.read_from_file!(@names),
                    {_kind, names} <- kinds,
                    name <- names,
                    do: name

  @configuration ["Dockerfile", "pumphouse.yaml", "AGENTS.md"]

  @doc "Why a file needs a close look: it decides which packages are installed, or how the project is built and worked on."
  def highlight(path) when is_binary(path) do
    name = Path.basename(path)

    cond do
      name in @dependencies -> :dependency
      name in @configuration or String.starts_with?(path, ".github/") -> :configuration
      true -> nil
    end
  end

  @doc "The files that the branch changes, with those that need a close look first."
  def changed(%Change{files: files}) when is_list(files) do
    files |> Enum.filter(& &1.changed) |> Enum.sort_by(&{highlight(&1.path) == nil, &1.path})
  end

  @doc "The files that the branch changes and `build.md` does not list."
  def unplanned(%Change{} = change),
    do: for(%ChangeFile{} = file <- changed(change), unplanned?(change, file), do: file)

  # Every change has its own three files, which people have already approved.
  def unplanned?(%Change{} = change, %ChangeFile{changed: changed, planned: planned, path: path}) do
    own = for stage <- [:intent, :spec, :build], do: Change.stage_path(change, stage)
    changed and not planned and path not in own
  end
end
