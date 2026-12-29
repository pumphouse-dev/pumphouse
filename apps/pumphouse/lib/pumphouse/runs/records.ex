defmodule Pumphouse.Runs.RunToken do
  @moduledoc "A hash of a token that a runner was given. The token itself is never stored."
  use Pumphouse.Schema

  schema "run_tokens" do
    field :token_hash, :binary, redact: true
    field :expires_at, :utc_datetime_usec
    belongs_to :run, Pumphouse.Runs.Run
  end
end

defmodule Pumphouse.Runs.RunEvent do
  use Pumphouse.Schema

  schema "run_events" do
    field :sequence, :integer
    field :kind, Ecto.Enum, values: [:status, :message, :command, :output, :refused, :pushed]
    field :text, :string
    belongs_to :run, Pumphouse.Runs.Run
    timestamps(updated_at: false)
  end
end

defmodule Pumphouse.Runs.Instruction do
  use Pumphouse.Schema

  schema "instructions" do
    field :text, :string
    field :delivered_at, :utc_datetime_usec
    belongs_to :change, Pumphouse.Changes.Change
    belongs_to :run, Pumphouse.Runs.Run
    belongs_to :person, Pumphouse.Accounts.Person
    timestamps(updated_at: false)
  end
end

defmodule Pumphouse.Runs.ModelCost do
  use Pumphouse.Schema

  schema "model_costs" do
    field :sequence, :integer
    field :input_tokens, :integer
    field :cached_tokens, :integer
    field :output_tokens, :integer
    field :microdollars, :integer
    belongs_to :project, Pumphouse.Projects.Project
    belongs_to :run, Pumphouse.Runs.Run
    timestamps(updated_at: false)
  end
end
