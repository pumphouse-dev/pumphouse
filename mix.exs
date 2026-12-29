defmodule Pumphouse.Umbrella.MixProject do
  use Mix.Project

  def project do
    [
      apps_path: "apps",
      version: "0.1.0",
      start_permanent: Mix.env() == :prod,
      deps: [],
      releases: releases(),
      aliases: aliases()
    ]
  end

  # Each deployed program is its own release, so an image contains only its own code.
  defp releases do
    [
      pumphouse: [applications: [pumphouse: :permanent], include_executables_for: [:unix]],
      runner: [applications: [runner: :permanent], include_executables_for: [:unix]],
      controller: [applications: [controller: :permanent], include_executables_for: [:unix]],
      command_server: [
        applications: [command_server: :permanent],
        include_executables_for: [:unix]
      ]
    ]
  end

  defp aliases do
    [check: ["format --check-formatted", "compile --warnings-as-errors", "test"]]
  end

  def cli, do: [preferred_envs: [check: :test]]
end
