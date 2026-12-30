defmodule Pumphouse.Inbox do
  @moduledoc "Everything that waits for a person, across all projects."
  import Ecto.Query
  alias Pumphouse.Changes.{Change, Failure}
  alias Pumphouse.Releases.{Deployment, Release}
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

  @doc """
  The releases that wait, one for each project at most. One that waits for its approval is left out
  while anything is being deployed to production, because nobody can approve it until that ends.
  """
  def releases do
    newest = from r in Release, group_by: r.project_id, select: max(r.id)

    deploying =
      from d in Deployment,
        where: d.kind == :production and d.state == :running,
        select: d.project_id

    Repo.all(
      from r in Release,
        join: p in assoc(r, :project),
        where: r.id in subquery(newest) and p.state != :deleting,
        where:
          r.state == :failed or
            (r.state == :waiting and r.project_id not in subquery(deploying)),
        order_by: r.id,
        preload: [project: p]
    )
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
