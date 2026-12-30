defmodule Pumphouse.Reviews.Review do
  @moduledoc "One attempt to review one exact commit. It counts only once it is completed."
  use Pumphouse.Schema

  schema "reviews" do
    field :commit, :string
    field :completed_at, :utc_datetime_usec
    belongs_to :change, Pumphouse.Changes.Change
    belongs_to :run, Pumphouse.Runs.Run
    has_many :findings, Pumphouse.Reviews.Finding
    timestamps(updated_at: false)
  end
end
