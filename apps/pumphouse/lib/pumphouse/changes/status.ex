defmodule Pumphouse.Changes.Status do
  @moduledoc "What an open change is doing or waiting for, so that a list of changes can say it."
  alias Pumphouse.Changes.{Change, Failure}
  alias Pumphouse.Runs
  alias Pumphouse.Runs.Run

  @doc "The statuses of each open change, by its number. The changes' gates must be loaded."
  def of_all(changes) when is_list(changes) do
    open = Enum.filter(changes, &(&1.state == :open))
    runs = Runs.latest_of(open)
    Map.new(open, &{&1.number, of(&1, runs[&1.id])})
  end

  defp of(%Change{} = change, run) do
    if run && Run.active?(run) do
      # Nobody can decide on a gate until the run ends.
      [{:run, run} | failure(change)]
    else
      gate = Change.waiting_gate(change)

      statuses =
        if(run && Run.continuable?(run), do: [{:run, run}], else: []) ++
          if(gate, do: [{:gate, gate}], else: []) ++ failure(change)

      if statuses == [], do: [between_runs(change, run)], else: statuses
    end
  end

  defp failure(change) do
    case Failure.of(change) do
      nil -> []
      %Failure{kind: kind} -> [{:failure, kind}]
    end
  end

  defp between_runs(%Change{pull_state: :closed}, _run), do: :pull_closed

  # A run that finished without writing its file leaves nothing to decide on.
  defp between_runs(_change, %Run{stage: stage} = run) when stage in [:intent, :spec, :build],
    do: {:run, run}

  defp between_runs(%Change{gates: gates}, _run),
    do: if(Enum.all?(gates, &(&1.state == :approved)), do: :approved, else: :checks)
end
