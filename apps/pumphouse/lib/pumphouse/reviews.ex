defmodule Pumphouse.Reviews do
  @moduledoc """
  Reviews by an agent that has not seen how the code was written, and their findings.

  The first review of a change that finds anything leads to the change's only automatic fix pass.
  """
  import Ecto.Query
  alias Pumphouse.Changes.Change
  alias Pumphouse.Repo
  alias Pumphouse.Reviews.{Finding, Review}
  alias Pumphouse.Runs.Run

  def list(%Change{id: id}) do
    Repo.all(
      from r in Review,
        where: r.change_id == ^id,
        order_by: [desc: r.id],
        preload: [:run, findings: ^ranked()]
    )
  end

  def get(%Change{id: change_id}, id) when is_integer(id) do
    Repo.one(
      from r in Review,
        where: r.id == ^id and r.change_id == ^change_id,
        preload: [:run, findings: ^ranked()]
    )
  end

  defp ranked do
    from f in Finding,
      order_by: [
        fragment("CASE ? WHEN 'major' THEN 1 WHEN 'moderate' THEN 2 ELSE 3 END", f.severity),
        f.id
      ]
  end

  @doc "The completed review of the change's latest commit, or nil."
  def current(%Change{head_commit: nil}), do: nil

  def current(%Change{id: id, head_commit: commit}) do
    Repo.one(
      from r in completed(id),
        where: r.commit == ^commit,
        order_by: [desc: r.id],
        limit: 1,
        preload: [:run, findings: ^ranked()]
    )
  end

  defp completed(change_id),
    do:
      from(r in Review,
        as: :review,
        where: r.change_id == ^change_id and not is_nil(r.completed_at)
      )

  @doc "The review whose findings still have to go through the automatic fix pass, or nil."
  def pending_fix(%Change{id: id}) do
    first =
      Repo.one(
        from r in completed(id),
          where: exists(from f in Finding, where: f.review_id == parent_as(:review).id),
          order_by: r.id,
          limit: 1
      )

    if first do
      fixed? =
        Repo.exists?(
          from r in Run, where: r.fixes_review_id == ^first.id and r.state == :finished
        )

      if fixed?, do: nil, else: first
    end
  end

  @doc "The findings that a run has to fix."
  def to_fix(%Run{fixes_review_id: nil}), do: []

  def to_fix(%Run{fixes_review_id: id}),
    do: Repo.all(from f in ranked(), where: f.review_id == ^id)

  @doc "Notes which commit a review run looks at."
  def begin(%Run{stage: :review, id: run_id, change_id: change_id}, commit)
      when is_binary(commit),
      do: Repo.insert!(%Review{run_id: run_id, change_id: change_id, commit: commit})

  def of_run(%Run{stage: :review, id: id}), do: Repo.get_by!(Review, run_id: id)

  def complete(%Run{} = run, findings) when is_list(findings) do
    review = of_run(run)

    Repo.update_all(from(r in Review, where: r.id == ^review.id),
      set: [completed_at: DateTime.utc_now()]
    )

    for %Protocol.Finding{} = finding <- findings do
      Repo.insert!(
        struct!(Finding, [review_id: review.id] ++ Map.to_list(Map.from_struct(finding)))
      )
    end

    :ok
  end
end
