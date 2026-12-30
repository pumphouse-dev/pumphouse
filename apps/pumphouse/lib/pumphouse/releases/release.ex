defmodule Pumphouse.Releases.Release do
  @moduledoc "One image built from `main`. Only `Pumphouse.Releases` changes its state."
  use Pumphouse.Schema
  alias Pumphouse.Releases.Transitions

  schema "releases" do
    field :number, :integer
    field :commit, :string
    field :state, Ecto.Enum, values: Transitions.states()
    field :digest, :string
    field :health_path, :string

    # The version of the shared CI workflow that the commit names. A build with an older one is refused.
    field :workflow_version, :string
    field :failure, Ecto.Enum, values: [:build, :staging, :superseded]
    field :error, :string
    belongs_to :project, Pumphouse.Projects.Project
    timestamps()
  end
end
