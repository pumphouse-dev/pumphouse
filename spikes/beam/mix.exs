defmodule Spike.MixProject do
  use Mix.Project

  def project do
    [app: :spike, version: "0.0.1", elixir: "~> 1.20", start_permanent: true, deps: deps()]
  end

  def application, do: [extra_applications: [:logger, :inets, :ssl], mod: {Spike, []}]

  defp deps, do: [{:bandit, "~> 1.5"}, {:req, "~> 0.5"}]
end
