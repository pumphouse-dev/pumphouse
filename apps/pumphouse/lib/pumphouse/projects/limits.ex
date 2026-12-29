defmodule Pumphouse.Projects.Limits do
  use Pumphouse.Schema

  schema "project_limits" do
    field :monthly_microdollars, :integer, default: 20_000_000
    field :active_runs, :integer, default: 3
    belongs_to :project, Pumphouse.Projects.Project
  end
end
