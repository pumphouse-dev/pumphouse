defmodule Mix.Tasks.Pumphouse.Online do
  @shortdoc "Brings everything back."
  @moduledoc "Brings everything back. The Makefile calls this."
  use Mix.Task

  @requirements ["app.config"]

  @impl true
  def run(_arguments) do
    Cli.World.open() |> Cli.Switch.online(System.get_env("FORCE") == "1") |> Cli.World.close()
  end
end
