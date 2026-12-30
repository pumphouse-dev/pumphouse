defmodule Pumphouse.Releases.Environment do
  @moduledoc """
  A place where a project runs, and the digest that should run there. Its state is what the
  controller last said about it, so a site that sleeps keeps the state that it had.
  """
  use Pumphouse.Schema

  schema "environments" do
    field :kind, Ecto.Enum, values: [:preview, :staging, :production]
    field :state, Ecto.Enum, values: [:pending, :healthy, :failed, :removing, :removed]
    field :digest, :string
    field :health_path, :string
    field :error, :string
    field :asleep, :boolean, default: false
    # When the site was last deployed or woken. Visits do not change it.
    field :woken_at, :utc_datetime_usec
    belongs_to :project, Pumphouse.Projects.Project
    belongs_to :change, Pumphouse.Changes.Change
    # A preview has no deployment.
    belongs_to :deployment, Pumphouse.Releases.Deployment
    timestamps()
  end
end
