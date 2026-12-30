defmodule Pumphouse.Projects.Limits do
  @moduledoc "What one project may spend and use. Only the owner changes these."
  use Pumphouse.Schema

  @sizes Protocol.SiteSize.all()

  schema "project_limits" do
    field :monthly_microdollars, :integer, default: 20_000_000
    field :active_runs, :integer, default: 3
    field :site_size, Ecto.Enum, values: @sizes, default: :small
    # How many copies of the site run in production.
    field :replicas, :integer, default: 1
    belongs_to :project, Pumphouse.Projects.Project
  end

  @doc "Turns what someone typed into limits, or says what is wrong with it."
  def parse(%{
        "dollars" => dollars,
        "active_runs" => active_runs,
        "site_size" => site_size,
        "replicas" => replicas
      })
      when is_binary(dollars) and is_binary(active_runs) and is_binary(site_size) and
             is_binary(replicas) do
    with {:ok, microdollars} <- microdollars(String.trim(dollars)),
         {:ok, active_runs} <- active_runs(String.trim(active_runs)),
         {:ok, site_size} <- site_size(site_size),
         {:ok, replicas} <- replicas(String.trim(replicas)) do
      {:ok,
       %{
         monthly_microdollars: microdollars,
         active_runs: active_runs,
         site_size: site_size,
         replicas: replicas
       }}
    end
  end

  # Text is split into digits, because a float cannot hold every number of cents.
  defp microdollars(text) do
    case Regex.run(~r/\A(\d{1,4})(?:\.(\d{1,2}))?\z/, text, capture: :all_but_first) do
      [dollars] ->
        {:ok, String.to_integer(dollars) * 1_000_000}

      [dollars, cents] ->
        {:ok, String.to_integer(dollars <> String.pad_trailing(cents, 2, "0")) * 10_000}

      nil ->
        {:error, "Write the spending limit in dollars, from 0 to 9999.99."}
    end
  end

  defp active_runs(text) do
    case Integer.parse(text) do
      {count, ""} when count in 1..10 -> {:ok, count}
      _ -> {:error, "A project can have from 1 to 10 active runs."}
    end
  end

  defp replicas(text) do
    case Integer.parse(text) do
      {count, ""} when count in 1..5 -> {:ok, count}
      _ -> {:error, "Production can run from 1 to 5 copies of the site."}
    end
  end

  defp site_size(text) do
    case Enum.find(@sizes, &(Atom.to_string(&1) == text)) do
      nil -> {:error, "Choose one of the sizes."}
      size -> {:ok, size}
    end
  end
end
