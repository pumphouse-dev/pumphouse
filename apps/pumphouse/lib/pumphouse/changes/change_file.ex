defmodule Pumphouse.Changes.ChangeFile do
  @moduledoc "A file that a change's plan names, that its branch changes, or both."
  use Pumphouse.Schema

  schema "change_files" do
    field :path, :string
    field :planned, :boolean
    field :changed, :boolean
    field :patch, :string
    belongs_to :change, Pumphouse.Changes.Change
  end
end
