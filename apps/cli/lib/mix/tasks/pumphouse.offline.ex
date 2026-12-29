defmodule Mix.Tasks.Pumphouse.Offline do
  @shortdoc "Takes everything offline."
  @moduledoc "Takes everything offline. The Makefile calls this."
  use Mix.Task

  @requirements ["app.config"]

  @impl true
  def run(_arguments) do
    Cli.World.open() |> Cli.Switch.offline() |> Cli.World.close()
  end
end
