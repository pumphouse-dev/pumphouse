defmodule Pumphouse.Releases.Deployment do
  @moduledoc "One attempt to run a release in staging or production, and who asked for it."
  use Pumphouse.Schema

  schema "deployments" do
    field :kind, Ecto.Enum, values: [:staging, :production]
    field :cause, Ecto.Enum, values: [:automatic, :retry, :approval, :rollback]
    field :state, Ecto.Enum, values: [:running, :healthy, :failed]
    # The changes that the approver saw.
    field :change_list, :string
    field :error, :string
    field :ended_at, :utc_datetime_usec
    belongs_to :project, Pumphouse.Projects.Project
    belongs_to :release, Pumphouse.Releases.Release
    belongs_to :person, Pumphouse.Accounts.Person
    timestamps(updated_at: false)
  end
end
