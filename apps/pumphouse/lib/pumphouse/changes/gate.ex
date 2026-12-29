defmodule Pumphouse.Changes.Gate do
  use Pumphouse.Schema

  schema "gates" do
    field :name, Ecto.Enum, values: Pumphouse.Changes.Gates.names()
    field :state, Ecto.Enum, values: [:closed, :waiting, :approved]
    belongs_to :change, Pumphouse.Changes.Change
  end
end
