defmodule Pumphouse.MixProject do
  use Mix.Project

  def project do
    [
      app: :pumphouse,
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
    [
      extra_applications: [:logger, :runtime_tools, :inets, :ssl],
      mod: {Pumphouse.Application, []}
    ]
  end

  defp elixirc_paths(env) when env in [:dev, :test], do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:protocol, in_umbrella: true},
      {:phoenix, "~> 1.8"},
      {:phoenix_live_view, "~> 1.2"},
      {:phoenix_html, "~> 4.4"},
      {:bandit, "~> 1.16"},
      {:ecto_sql, "~> 3.15"},
      {:ecto_sqlite3, "~> 0.27.0"},
      {:oban, "~> 2.24"},
      {:req, "~> 0.7.5"},
      {:jose, "~> 1.11"},
      {:mdex, "~> 0.16.1"},
      {:mdex_native, "~> 0.5"},
      {:yaml_elixir, "~> 2.14"},
      {:lazy_html, "~> 0.1.17", only: :test}
    ]
  end
end
