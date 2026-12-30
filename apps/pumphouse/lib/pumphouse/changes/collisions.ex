defmodule Pumphouse.Changes.Collisions do
  @moduledoc """
  Finds open changes of one project that touch the same files. A change's files are the ones that
  its plan lists and the ones that its branch changes. Nothing is stored, so a warning is never old.
  """
  import Ecto.Query
  alias Pumphouse.Changes.{Change, ChangeFile}
  alias Pumphouse.Projects.Project
  alias Pumphouse.Repo

  @doc "For each change that overlaps with others, the numbers of those changes with the shared paths."
  def in_project(%Project{id: id}) do
    Repo.all(
      from mine in ChangeFile,
        join: theirs in ChangeFile,
        on: theirs.path == mine.path and theirs.change_id != mine.change_id,
        join: c in Change,
        on: c.id == mine.change_id and c.project_id == ^id and c.state in [:open, :merging],
        join: other in Change,
        on:
          other.id == theirs.change_id and other.project_id == ^id and
            other.state in [:open, :merging],
        order_by: [other.number, mine.path],
        select: {c.number, other.number, mine.path}
    )
    |> Enum.group_by(&elem(&1, 0), fn {_number, other, path} -> {other, path} end)
    |> Map.new(fn {number, pairs} ->
      {number, Enum.group_by(pairs, &elem(&1, 0), &elem(&1, 1))}
    end)
  end

  def of(%Change{number: number, project: %Project{} = project}),
    do: project |> in_project() |> Map.get(number, %{})
end
