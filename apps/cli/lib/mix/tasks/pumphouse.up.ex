defmodule Mix.Tasks.Pumphouse.Up do
  @shortdoc "Creates the installation, or applies changes to it."
  @moduledoc "Creates the installation, or applies changes to it. The Makefile calls this."
  use Mix.Task

  @requirements ["app.config"]

  @impl true
  def run(_arguments) do
    Cli.World.open() |> Cli.Up.run() |> Cli.World.close()
  end
end
