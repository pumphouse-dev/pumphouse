defmodule Protocol.Run do
  @moduledoc "What a runner needs to know about its run. The runner reads it before every model call."
  use Protocol.Message

  @stages [:intent, :spec, :build, :code, :rebase, :conflicts, :review]
  def stages, do: @stages

  message do
    field :id, Types.id()
    field :project, Types.project()
    field :change, Types.change()
    field :stage, {:enum, [:intent, :spec, :build, :code, :rebase, :conflicts, :review]}
    field :active, :boolean
    field :budget_left, :boolean
    field :repository, {:format, 200, ~r/\A[A-Za-z0-9._-]+\/[A-Za-z0-9._-]+\z/}
    field :branch, {:format, 40, ~r/\Achanges\/[0-9]{4,6}\z/}
    field :base, Types.commit()
    field :model, {:format, 100, ~r/\A[a-z0-9.-]+\z/}
    field :title, {:string, 500}
    field :instructions, {:list, {:message, Protocol.Instruction}, 1000}
    field :history, {:string, 400_000}, optional: true
    # Only the automatic fix pass gets the findings that it has to fix.
    field :findings, {:list, {:message, Protocol.Finding}, 100}
  end
end

defmodule Protocol.RunUpdate do
  @moduledoc "What a runner reports about its run. Events and costs are numbered, so a repeated report is harmless."
  use Protocol.Message

  message do
    field :state, {:enum, [:running, :finished, :interrupted, :over_budget, :failed]}
    field :events, {:list, {:message, Protocol.RunEvent}, 200}
    field :costs, {:list, {:message, Protocol.Cost}, 50}
    field :pushed, Types.commit(), optional: true
    # A rebase stopped before it pushed anything, because an agent has to resolve conflicts.
    field :conflicts, :boolean, optional: true
    # A finished review always has a list, even if it is empty.
    field :findings, {:list, {:message, Protocol.Finding}, 100}, optional: true
    field :error, Types.error(), optional: true
  end
end
