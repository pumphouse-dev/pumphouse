defmodule Pumphouse.Runs.Run do
  use Pumphouse.Schema

  @active [:queued, :starting, :running]
  @ended [:finished, :stopped, :interrupted, :over_budget, :failed]

  schema "runs" do
    field :stage, Ecto.Enum, values: Protocol.Run.stages()
    field :state, Ecto.Enum, values: @active ++ @ended
    field :waiting_for, :string
    field :error, :string
    field :token_issued_at, :utc_datetime_usec
    field :last_seen_at, :utc_datetime_usec
    field :started_at, :utc_datetime_usec
    field :ended_at, :utc_datetime_usec
    belongs_to :change, Pumphouse.Changes.Change
    belongs_to :project, Pumphouse.Projects.Project
    belongs_to :person, Pumphouse.Accounts.Person
    timestamps()
  end

  def active_states, do: @active
  def ended_states, do: @ended
  def active?(%__MODULE__{state: state}), do: state in @active
  # A developer can continue these with a button.
  def continuable?(%__MODULE__{state: state}),
    do: state in [:interrupted, :over_budget, :failed, :stopped]
end
