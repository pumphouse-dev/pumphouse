defmodule Pumphouse.Changes.Approval do
  @moduledoc "One decision about a gate, with the person and the exact commit that they saw."
  use Pumphouse.Schema

  schema "approvals" do
    field :gate, Ecto.Enum, values: Pumphouse.Changes.Gates.names()
    field :decision, Ecto.Enum, values: [:approved, :rejected]
    field :commit, :string
    field :comment, :string
    belongs_to :change, Pumphouse.Changes.Change
    belongs_to :person, Pumphouse.Accounts.Person
    timestamps(updated_at: false)
  end
end
