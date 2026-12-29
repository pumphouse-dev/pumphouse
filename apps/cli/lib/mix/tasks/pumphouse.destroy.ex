defmodule Mix.Tasks.Pumphouse.Destroy do
  @shortdoc "Deletes one project for good."
  @moduledoc "Deletes one project for good. The Makefile calls this."
  use Mix.Task

  @requirements ["app.config"]

  @impl true
  def run(_arguments) do
    case System.get_env("PROJECT") do
      name when name in [nil, ""] -> Mix.raise("Name the project: make destroy PROJECT=<name>")
      name -> Cli.World.open() |> Cli.Destroy.run(name) |> Cli.World.close()
    end
  end
end
