defmodule Pumphouse.Changes.Comment do
  @moduledoc "What one person tells the others about a change. Agents never see it, and it changes no gate."
  use Pumphouse.Schema

  schema "comments" do
    field :text, :string
    belongs_to :change, Pumphouse.Changes.Change
    belongs_to :person, Pumphouse.Accounts.Person
    timestamps(updated_at: false)
  end
end
