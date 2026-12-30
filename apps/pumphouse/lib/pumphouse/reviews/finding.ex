defmodule Pumphouse.Reviews.Finding do
  use Pumphouse.Schema

  schema "findings" do
    field :severity, Ecto.Enum, values: [:major, :moderate, :minor]
    field :path, :string
    field :line, :integer
    field :summary, :string
    field :detail, :string
    belongs_to :review, Pumphouse.Reviews.Review
  end
end
