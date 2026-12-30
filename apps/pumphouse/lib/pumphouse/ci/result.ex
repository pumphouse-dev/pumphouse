defmodule Pumphouse.CI.Result do
  @moduledoc "The latest CI outcome for one exact commit."
  use Pumphouse.Schema

  @outcomes [:success, :failure, :cancelled, :skipped]

  schema "ci_results" do
    field :commit, :string
    field :state, Ecto.Enum, values: [:running, :passed, :failed, :unreported]
    field :check, Ecto.Enum, values: @outcomes
    field :image, Ecto.Enum, values: @outcomes
    field :publish, Ecto.Enum, values: @outcomes
    field :digest, :string
    field :github_run_id, :integer
    field :attempt, :integer
    field :error, :string
    belongs_to :project, Pumphouse.Projects.Project
    belongs_to :change, Pumphouse.Changes.Change
    timestamps()
  end
end
