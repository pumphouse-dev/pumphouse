defmodule Controller.MixProject do
  use Mix.Project

  def project do
    [
      app: :controller,
      version: "0.1.0",
      build_path: "../../_build",
      config_path: "../../config/config.exs",
      deps_path: "../../deps",
      lockfile: "../../mix.lock",
      elixir: "~> 1.20",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  def application do
    [extra_applications: [:logger, :inets, :ssl], mod: {Controller.Application, []}]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:protocol, in_umbrella: true},
      {:req, "~> 0.7.5"},
      {:bandit, "~> 1.16", only: :test}
    ]
  end
end
