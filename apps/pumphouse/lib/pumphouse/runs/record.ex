defmodule Pumphouse.Runs.Record do
  @moduledoc "A change's recorded history as text, which lets a new run continue where earlier runs stopped."
  import Ecto.Query
  alias Pumphouse.Changes.{Approval, Change}
  alias Pumphouse.{Repo, Reviews}
  alias Pumphouse.Reviews.Review
  alias Pumphouse.Runs.{Instruction, Run, RunEvent}

  @max_bytes 200_000
  @max_event 4_000

  def text(%Run{id: id, change_id: change_id}) do
    # Of a review, only its findings count. How it reached them is of no use to other runs.
    runs =
      Repo.all(
        from r in Run,
          where: r.change_id == ^change_id and r.id < ^id and r.stage != :review,
          select: {r.id, r.stage}
      )

    ids = Enum.map(runs, &elem(&1, 0))
    stages = Map.new(runs)

    instructions =
      for i <-
            Repo.all(
              from i in Instruction,
                where: i.change_id == ^change_id and i.run_id in ^ids,
                preload: :person
            ) do
        {i.inserted_at, "#{i.person.username} wrote: #{i.text}"}
      end

    approvals =
      for a <- Repo.all(from a in Approval, where: a.change_id == ^change_id, preload: :person) do
        {a.inserted_at,
         "#{a.person.username} #{a.decision} the #{a.gate} at #{a.commit}. #{a.comment}"}
      end

    events =
      for e <- Repo.all(from e in RunEvent, where: e.run_id in ^ids) do
        {e.inserted_at,
         "[#{stages[e.run_id]} run, #{e.kind}] #{String.slice(e.text, 0, @max_event)}"}
      end

    findings =
      for %Review{completed_at: %DateTime{} = at} = review <-
            Reviews.list(%Change{id: change_id}),
          finding <- review.findings do
        {at,
         "[review of #{review.commit}] #{finding.severity}, #{finding.path}: #{finding.summary} #{finding.detail}"}
      end

    (instructions ++ approvals ++ events ++ findings)
    |> Enum.sort_by(&elem(&1, 0), {:desc, DateTime})
    |> Enum.map(&elem(&1, 1))
    |> newest(@max_bytes, [])
    |> Enum.join("\n")
  end

  defp newest([line | rest], left, kept) when byte_size(line) < left,
    do: newest(rest, left - byte_size(line) - 1, [line | kept])

  defp newest(_rest, _left, kept), do: kept
end
