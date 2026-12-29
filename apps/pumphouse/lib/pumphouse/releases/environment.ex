defmodule Pumphouse.Releases.Environment do
  @moduledoc "A place where a project runs, and the digest that should run there."
  use Pumphouse.Schema

  schema "environments" do
    field :kind, Ecto.Enum, values: [:preview, :staging, :production]
    field :state, Ecto.Enum, values: [:pending, :healthy, :failed, :removing, :removed]
    field :digest, :string
    field :health_path, :string
    field :error, :string
    belongs_to :project, Pumphouse.Projects.Project
    belongs_to :change, Pumphouse.Changes.Change
    timestamps()
  end
end
