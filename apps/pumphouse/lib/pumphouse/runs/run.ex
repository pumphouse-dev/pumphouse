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
    # A Build approval counts only once the rebase shows that main left the change's files alone.
    belongs_to :approver, Pumphouse.Accounts.Person
    field :approved_commit, :string
    # The review whose findings this run has to fix.
    belongs_to :fixes_review, Pumphouse.Reviews.Review
    timestamps()
  end

  # A rebase replays commits that already exist, so it needs no agent and spends nothing.
  def sandbox?(%__MODULE__{stage: stage}), do: stage != :rebase

  @doc "The kinds of run that the limit on active runs neither counts nor holds up."
  def unlimited, do: [:rebase, :conflicts]

  def active_states, do: @active
  def ended_states, do: @ended
  def active?(%__MODULE__{state: state}), do: state in @active
  # A developer can continue these with a button.
  def continuable?(%__MODULE__{state: state}),
    do: state in [:interrupted, :over_budget, :failed, :stopped]
end
