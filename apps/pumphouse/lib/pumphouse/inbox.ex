defmodule Pumphouse.Inbox do
  @moduledoc "Everything that waits for a person, across all projects."
  import Ecto.Query
  alias Pumphouse.Changes.{Change, Failure}
  alias Pumphouse.Repo
  alias Pumphouse.Runs.Run

  defmodule Item do
    @moduledoc "One change that waits, with the gate to decide on, the run that ended early, and the check that failed."
    @enforce_keys [:change, :gate, :run, :failure]
    defstruct [:change, :gate, :run, :failure]
  end

  @doc "The changes that wait, starting with the one that has waited longest."
  def list do
    changes =
      Repo.all(
        from c in Change,
          join: p in assoc(c, :project),
          where: c.state == :open and p.state == :active,
          preload: [:gates, project: p]
      )

    runs = latest_runs()

    changes
    |> Enum.map(fn change ->
      run = runs[change.id]

      {run,
       %Item{
         change: change,
         gate: Change.waiting_gate(change),
         run: if(needs_person?(run), do: run),
         failure: Failure.of(change)
       }}
    end)
    |> Enum.reject(fn {_run, item} ->
      item.gate == nil and item.run == nil and item.failure == nil
    end)
    |> Enum.sort_by(fn {run, item} -> {since(run), item.change.id} end)
    |> Enum.map(&elem(&1, 1))
  end

  defp latest_runs do
    latest =
      from r in Run,
        join: c in assoc(r, :change),
        where: c.state == :open,
        group_by: r.change_id,
        select: max(r.id)

    Map.new(Repo.all(from r in Run, where: r.id in subquery(latest)), &{&1.change_id, &1})
  end

  # Someone who stopped a run already knows about it.
  defp needs_person?(%Run{state: state}), do: state in [:interrupted, :over_budget, :failed]
  defp needs_person?(nil), do: false

  # A change starts to wait when its last run ends.
  defp since(%Run{ended_at: %DateTime{} = ended_at}), do: DateTime.to_unix(ended_at, :microsecond)
  defp since(_run), do: 0
end
